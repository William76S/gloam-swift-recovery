@preconcurrency import AVFoundation
import CoreImage
import Foundation

public struct CaptureOptions: Equatable, Sendable {
    public var front = false
    public var lensScale = 1.0
    public var mirror = true
    public var video = false
    public var sound = false
    public var live = false
    public var dynamicRange: VideoRange = .sdr
    public var lockWhiteBalance = false
    public var globalMapping = false
    public var fps = 30
    public var shortEdge = 1080
    public var stabilization = 1
    public var raw = false
    public var highQuality = false
    public var flash = false
    public init() {}
}
public enum CameraEvent {
    case capabilities(wide: Bool, lens: Double, maximum: Double, choices: [Float], actual: Float, silent: Bool)
    case started(raw: Bool, flash: Bool)
    case selectedStop(Float?)
    case videoOptions(VideoCapabilities)
    case frame(CGImage)
    case format(live: Bool, maxCapture: Bool, fps: Int, shortEdge: Int)
    case photo(Data, raw: Data?, maxCapture: Bool, proRAW: Bool, zoom: Double)
    case livePhoto(Data, URL, CMTime)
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
    private var rotation: CaptureRotation = .portrait
    public func rotate(_ to: CaptureRotation) {
        control.async { [self] in
            rotation = to; applyRotation()
        }
    }
    private func applyRotation() {
        #if os(iOS)
            for output in session.outputs {
                if output === movies && movieInProgress { continue }
                if output === photos && pending != nil { continue }
                guard let connection = output.connection(with: .video), connection.isVideoOrientationSupported
                else { continue }
                switch rotation {
                case .portrait: connection.videoOrientation = .portrait
                case .upsideDown: connection.videoOrientation = .portraitUpsideDown
                case .left: connection.videoOrientation = .landscapeLeft
                case .right: connection.videoOrientation = .landscapeRight
                }
            }
        #endif
    }
    private var selected: CaptureOptions?
    private var recipe = Recipe()
    private var pending: PhotoReceiver?
    private var movieInProgress = false
    private var desired: CaptureOptions?
    private var needsRestart = false
    private var recoveredOnce = false
    private var balanceWasAutomatic = false
    private var lastPreviewTime = -Double.infinity
    private let receive: (CameraEvent) -> Void

    public init(receive: @escaping (CameraEvent) -> Void) {
        self.receive = receive
        super.init()
        videoFrames.alwaysDiscardsLateVideoFrames = true
        videoFrames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoFrames.setSampleBufferDelegate(self, queue: frames)
        NotificationCenter.default.addObserver(
            self, selector: #selector(runtimeFailure), name: AVCaptureSession.runtimeErrorNotification,
            object: session)
        #if os(iOS)
            NotificationCenter.default.addObserver(
                self, selector: #selector(audioChanged(_:)), name: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance())
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification,
            object: session)
        NotificationCenter.default.addObserver(
            self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification,
            object: session)
    }

    deinit { NotificationCenter.default.removeObserver(self) }
    private func emit(_ event: CameraEvent) { DispatchQueue.main.async { [receive] in receive(event) } }
    @objc private func interrupted() {
        control.async { [self] in
            guard desired != nil else { return }
            if movies.isRecording { movies.stopRecording() }
            emit(.unavailable(Resources.text("camera.mode-switching", "Camera interrupted")))
        }
    }
    @objc private func interruptionEnded() {
        control.async { [self] in
            guard desired != nil else { return }
            needsRestart = true
            resumeIfNeeded()
        }
    }
    @objc private func runtimeFailure() {
        control.async { [self] in
            guard desired != nil else { return }
            guard !recoveredOnce else { emit(.unavailable(CameraProblem.noCamera.localizedDescription)); return }
            recoveredOnce = true
            selected = nil
            needsRestart = true
            if movies.isRecording { movies.stopRecording() }
            emit(.unavailable(Resources.text("video.retrying", "Reinitializing camera")))
            resumeIfNeeded()
        }
    }
    #if os(iOS)
        @objc private func audioChanged(_ notification: Notification) {
            guard let number = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber,
                let type = AVAudioSession.InterruptionType(rawValue: number.uintValue)
            else { return }
            control.async { [self] in
                guard let configuration = desired, configuration.sound else { return }
                if type == .began {
                    if movies.isRecording { movies.stopRecording() }
                } else {
                    selected = nil
                    needsRestart = true
                    resumeIfNeeded()
                }
            }
        }
    #endif
    private var isSessionInterrupted: Bool {
        #if os(iOS)
            return session.isInterrupted
        #else
            return false
        #endif
    }
    private func resumeIfNeeded() {
        guard needsRestart, let options = desired, pending == nil, !movieInProgress, !isSessionInterrupted else {
            return
        }
        needsRestart = false
        run(options)
    }
    public func update(_ recipe: Recipe) { frames.async { [self] in self.recipe = recipe } }
    public func stop() {
        control.async { [self] in
            desired = nil; needsRestart = false
            if movies.isRecording { movies.stopRecording() }
            if session.isRunning { session.stopRunning() }
        }
    }
    public func start(_ options: CaptureOptions) {
        control.async { [self] in
            desired = options
            recoveredOnce = false
            if pending != nil || movieInProgress || isSessionInterrupted { needsRestart = true; return }
            run(options)
        }
    }
    private func run(_ options: CaptureOptions) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == (.authorized) else {
            emit(.unavailable(CameraProblem.noPermission.localizedDescription)); return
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
            #if compiler(>=6.4)
                if #available(iOS 27.0, *), session.supportsControls {
                    updateAperturePicker(values)
                }
            #endif
            let wide =
                !options.front
                && AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
            emit(
                .capabilities(
                    wide: wide, lens: options.lensScale,
                    maximum: options.lensScale < 1
                        ? 6 : min(8, options.lensScale * Double(device?.maxAvailableVideoZoomFactor ?? 1)),
                    choices: values, actual: device?.lensAperture ?? 0, silent: silent))
        #endif
        #if os(iOS)
            let maxAvailable =
                !options.video && !options.live && photos.isAppleProRAWEnabled
                && photos.availableRawPhotoPixelFormatTypes.contains(
                    where: AVCapturePhotoOutput.isAppleProRAWPixelFormat)
                && Int(photos.maxPhotoDimensions.width) * Int(photos.maxPhotoDimensions.height) > 13_000_000
            let fps = device?.activeVideoMinFrameDuration.seconds ?? 0
            let dimensions = device?.activeFormat.formatDescription.dimensions
            if options.video, let device {
                emit(.videoOptions(.scan(device, audio: movies.connection(with: .audio) != nil)))
            }
            emit(
                .format(
                    live: !options.video && photos.isLivePhotoCaptureSupported, maxCapture: maxAvailable,
                    fps: fps.isFinite && fps > 0 ? Int((1 / fps).rounded()) : 0,
                    shortEdge: Int(dimensions?.height ?? 0)))
            emit(
                .started(
                    raw: !options.video && !photos.availableRawPhotoPixelFormatTypes.isEmpty,
                    flash: device?.hasFlash == true))
        #else
            emit(.started(raw: false, flash: false))
        #endif
    }

    #if os(iOS) && compiler(>=6.4)
        @available(iOS 27.0, *)
        private func updateAperturePicker(_ values: [Float]) {
            guard session.supportsControls else { return }
            for existing in session.controls where existing is AVCaptureIndexPicker {
                session.removeControl(existing)
            }
            guard values.count > 1 else { return }
            let labels =
                [Resources.text("camera.aperture.auto", "Auto")] + values.map { String(format: "ƒ/%.3g", $0) }
            let control = AVCaptureIndexPicker(
                Resources.text("camera.aperture.title", "Lens Aperture"), symbolName: "camera.aperture",
                localizedIndexTitles: labels)
            control.setActionQueue(self.control) { [weak self, weak control] index in
                guard let self, let control, self.session.controls.contains(where: { $0 === control }),
                    index >= 0, index <= values.count
                else { return }
                self.emit(.selectedStop(index == 0 ? nil : values[index - 1]))
            }
            if session.canAddControl(control) { session.addControl(control) }
        }
    #endif
    private func configure(_ o: CaptureOptions) throws {
        #if os(iOS)
            let kind: AVCaptureDevice.DeviceType =
                o.front || o.lensScale == 1
                ? .builtInWideAngleCamera : o.lensScale < 1 ? .builtInUltraWideCamera : .builtInTelephotoCamera
            let source = AVCaptureDevice.default(kind, for: .video, position: o.front ? .front : .back)
        #else
            let source = AVCaptureDevice.default(for: .video)
        #endif
        guard let source else { throw CameraProblem.noCamera }
        let input = try AVCaptureDeviceInput(device: source)
        session.beginConfiguration()
        #if os(iOS)
            session.automaticallyConfiguresCaptureDeviceForWideColor = !o.video
        #endif
        defer { session.commitConfiguration() }
        #if os(iOS)
            if photos.isLivePhotoCaptureEnabled { photos.isLivePhotoCaptureEnabled = false }
            if photos.isAppleProRAWEnabled { photos.isAppleProRAWEnabled = false }
        #endif
        for output in session.outputs { session.removeOutput(output) }
        for item in session.inputs { session.removeInput(item) }
        guard session.canAddInput(input) else { throw CameraProblem.noCamera }
        session.addInput(input)
        device = source
        let preset: AVCaptureSession.Preset =
            o.video
            ? (o.shortEdge == 2160 && session.canSetSessionPreset(.hd4K3840x2160)
                ? .hd4K3840x2160 : (o.shortEdge == 720 ? .hd1280x720 : .hd1920x1080))
            : .photo
        session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
        if (o.video || o.live) && o.sound && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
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
                if o.live && photos.isLivePhotoCaptureSupported {
                    photos.isLivePhotoCaptureEnabled = true
                } else if !o.live && photos.isAppleProRAWSupported {
                    photos.isAppleProRAWEnabled = true
                }
                if let dims = source.activeFormat.supportedMaxPhotoDimensions.max(by: {
                    Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
                }) {
                    photos.maxPhotoDimensions = dims
                }
            }
        #endif
        #if os(iOS)
            if o.video {
                let dimensions = source.activeFormat.formatDescription.dimensions
                let candidates = source.formats.filter {
                    $0.formatDescription.dimensions.height == dimensions.height
                        && $0.formatDescription.dimensions.width == dimensions.width
                        && VideoCapabilities.supports($0, fps: o.fps, range: o.dynamicRange)
                }
                let format = candidates.first { !$0.isVideoBinned } ?? candidates.first
                let useCustom = format != nil && session.canSetSessionPreset(.inputPriority)
                if useCustom { session.sessionPreset = .inputPriority }
                try source.lockForConfiguration()
                if useCustom, let format { source.activeFormat = format }
                let current = source.activeFormat
                let requested = useCustom ? o.dynamicRange : VideoRange.sdr
                if let space = requested.colorSpace, current.supportedColorSpaces.contains(space) {
                    source.activeColorSpace = space
                }
                if current.isGlobalToneMappingSupported && requested == .sdr {
                    source.isGlobalToneMappingEnabled = o.globalMapping
                }
                if current.videoSupportedFrameRateRanges.contains(where: {
                    $0.minFrameRate <= Double(o.fps) && Double(o.fps) <= $0.maxFrameRate
                }) {
                    let interval = CMTime(value: 1, timescale: CMTimeScale(o.fps))
                    source.activeVideoMinFrameDuration = interval
                    source.activeVideoMaxFrameDuration = interval
                }
                source.unlockForConfiguration()
                if let link = movies.connection(with: .video) {
                    if link.isVideoStabilizationSupported {
                        let mode = VideoCapabilities.stabilizationModes[min(3, max(0, o.stabilization))]
                        link.preferredVideoStabilizationMode =
                            current.isVideoStabilizationModeSupported(mode) ? mode : .off
                    }
                    if requested != .sdr && movies.availableVideoCodecTypes.contains(.hevc) {
                        movies.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: link)
                    }
                }
            }
        #endif
        for output in [videoFrames as AVCaptureOutput, target] {
            guard let link = output.connection(with: .video) else { continue }
            if link.isVideoMirroringSupported {
                link.automaticallyAdjustsVideoMirroring = false
                link.isVideoMirrored = o.front && o.mirror
            }
        }
        #if os(iOS)
            let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            let preferTen =
                o.video && o.dynamicRange != .sdr && videoFrames.availableVideoPixelFormatTypes.contains(tenBit)
            videoFrames.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: preferTen ? tenBit : kCVPixelFormatType_32BGRA
            ]
        #endif
        applyRotation()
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
                let adjusted = value / (self.selected?.lensScale ?? 1)
                d.videoZoomFactor = max(d.minAvailableVideoZoomFactor, min(d.maxAvailableVideoZoomFactor, adjusted))
            }
        #endif
    }
    public func aperture(_ value: Float?) {
        #if os(iOS) && compiler(>=6.4)
            if #available(iOS 27.0, *) {
                setDevice { [weak self] d in
                    let f = value ?? AVCaptureDevice.autoLensAperture
                    let t = AVCaptureDevice.autoExposureDuration
                    let iso = AVCaptureDevice.autoISO
                    guard d.isExposureModeSupported(.custom),
                        d.activeFormat.supportsExposureModeCustom(lensAperture: f, duration: t, iso: iso)
                    else {
                        self?.emit(.problem(Resources.text("camera.aperture.error", "Could not apply aperture.")));
                        return
                    }
                    d.setExposureModeCustom(lensAperture: f, duration: t, iso: iso, completionHandler: nil)
                    if let picker = self?.session.controls.compactMap({ $0 as? AVCaptureIndexPicker }).first {
                        let stops = d.activeFormat.recommendedLensApertureStops.map {
                            Float(truncating: $0 as NSNumber)
                        }
                        let index = value.flatMap { stops.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                        if index < picker.numberOfIndexes && picker.selectedIndex != index {
                            picker.selectedIndex = index
                        }
                    }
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
    public func torch(_ on: Bool) {
        setDevice { device in
            guard device.hasTorch && device.isTorchAvailable else { return }
            let desired: AVCaptureDevice.TorchMode = on ? .on : .off
            if device.isTorchModeSupported(desired) { device.torchMode = desired }
        }
    }
    public func shutter(raw: Bool, flash: Bool, highQuality: Bool, silent: Bool = false, maxMode: Bool = false) {
        control.async { [self] in
            guard session.isRunning, selected?.video == false, pending == nil,
                photos.connection(with: .video) != nil
            else {
                emit(.problem(CameraProblem.busy.localizedDescription)); return
            }
            let activeZoom: Double
            let settings: AVCapturePhotoSettings
            let destination: URL?
            let usesMax: Bool
            let isProRAW: Bool
            #if os(iOS)
                activeZoom = Double(device?.videoZoomFactor ?? 1)
                let live = selected?.live == true && photos.isLivePhotoCaptureEnabled
                destination =
                    live
                    ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
                    : nil
                let formats = photos.availableRawPhotoPixelFormatTypes
                let pro = maxMode ? formats.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) : nil
                let standard =
                    raw ? (formats.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat) ?? formats.first) : nil
                let rawFormat = live ? nil : (pro ?? standard)
                usesMax = pro != nil && !live
                isProRAW = rawFormat.map(AVCapturePhotoOutput.isAppleProRAWPixelFormat) ?? false
                if let format = rawFormat {
                    settings = AVCapturePhotoSettings(
                        rawPixelFormatType: format, processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                } else {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                }
                if let destination { settings.livePhotoMovieFileURL = destination }
                if flash, rawFormat == nil, device?.hasFlash == true, photos.supportedFlashModes.contains(.on) {
                    settings.flashMode = .on
                }
                if #available(iOS 18.0, *), silent, photos.isShutterSoundSuppressionSupported {
                    settings.isShutterSoundSuppressionEnabled = true
                }
                settings.photoQualityPrioritization =
                    rawFormat != nil && !usesMax ? .speed : (usesMax && highQuality ? .quality : .balanced)
                let format = device?.activeFormat.supportedMaxPhotoDimensions ?? []
                let ordinary = format.filter { Int($0.width) * Int($0.height) <= 13_000_000 }.max {
                    Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
                }
                settings.maxPhotoDimensions =
                    usesMax ? photos.maxPhotoDimensions : (ordinary ?? photos.maxPhotoDimensions)
            #else
                activeZoom = 1; destination = nil; usesMax = false; isProRAW = false
                settings = AVCapturePhotoSettings()
            #endif
            let receiver = PhotoReceiver { [weak self] result in
                guard let self else { return }
                self.control.async {
                    self.pending = nil
                    defer { self.resumeIfNeeded() }
                    self.applyRotation()
                    switch result {
                    case .success(let data):
                        if let destination, let time = data.2 {
                            self.emit(.livePhoto(data.0, destination, time))
                        } else {
                            if let destination {
                                try? FileManager.default.removeItem(at: destination)
                                self.emit(
                                    .problem(
                                        Resources.text(
                                            "camera.format-fallback",
                                            "Live Photo unavailable. Saving the still photo.")))
                            }
                            self.emit(
                                .photo(
                                    data.0, raw: data.1, maxCapture: usesMax && data.1 != nil,
                                    proRAW: isProRAW && data.1 != nil, zoom: activeZoom))
                        }
                    case .failure(let error):
                        if let destination { try? FileManager.default.removeItem(at: destination) }
                        self.emit(.problem(error.localizedDescription))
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
            if selected?.lockWhiteBalance == true, let device, device.isWhiteBalanceModeSupported(.locked) {
                do {
                    try device.lockForConfiguration()
                    balanceWasAutomatic = device.whiteBalanceMode != .locked
                    device.whiteBalanceMode = .locked
                    device.unlockForConfiguration()
                } catch { emit(.problem(error.localizedDescription)); return }
            }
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
            if balanceWasAutomatic, let device, device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                if (try? device.lockForConfiguration()) != nil {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                    device.unlockForConfiguration()
                }
            }
            balanceWasAutomatic = false
            defer { resumeIfNeeded() }
            applyRotation()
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
    let finish: (Result<(Data, Data?, CMTime?), Error>) -> Void
    private var image: Data?
    private var raw: Data?
    private var liveStillTime: CMTime?
    #if os(iOS)
        func photoOutput(
            _ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
            duration: CMTime, photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings,
            error: Error?
        ) {
            if error == nil { liveStillTime = photoDisplayTime }
        }
    #endif
    private var failure: Error?
    init(_ finish: @escaping (Result<(Data, Data?, CMTime?), Error>) -> Void) { self.finish = finish; super.init() }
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
            finish(.success((image, raw, liveStillTime)))
        } else {
            finish(.failure(failure ?? CameraProblem.cannotDecode))
        }
    }
}
