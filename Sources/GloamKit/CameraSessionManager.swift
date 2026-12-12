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
    case movie(CapturedMovie)
    case soundInterrupted
    case liveProgress(Double)
    case videoStill(VideoStill)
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
    private let audioSamples = AVCaptureAudioDataOutput()
    // The graph and its lifecycle belong to control. Only the frame queue
    // handles a live writer and the corresponding sample buffers.
    private var requestedStill: (id: UUID, settings: VideoTakeSettings)?
    private var take: VideoTake?
    private var takeIdentity: UUID?
    private var recordingID: UUID?
    private var closingMovie = false
    private var hasStarted = false
    private var movieInProgress: Bool { recordingID != nil }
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
                if output === videoFrames && movieInProgress { continue }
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
    private var desired: CaptureOptions?
    private var needsRestart = false
    private var recoveredOnce = false
    private var balanceWasAutomatic = false
    private var pacer = PreviewPacer()
    private let receive: (CameraEvent) -> Void

    public init(receive: @escaping (CameraEvent) -> Void) {
        self.receive = receive
        super.init()
        videoFrames.alwaysDiscardsLateVideoFrames = true
        videoFrames.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoFrames.setSampleBufferDelegate(self, queue: frames)
        audioSamples.setSampleBufferDelegate(self, queue: frames)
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
            if movieInProgress { endTake() }
            emit(
                .unavailable(
                    Resources.text(
                        selected?.video == true
                            ? "error.video-session-interrupted.message" : "camera.mode-switching",
                        "Camera interrupted")))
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
            if movieInProgress { endTake() }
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
                    if movieInProgress {
                        frames.async { [self] in take?.silence() }
                        emit(.soundInterrupted)
                    }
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
            if movieInProgress { endTake() }
            frames.async { [self] in
                if requestedStill != nil {
                    requestedStill = nil
                    emit(.problem(CameraProblem.cannotRender.localizedDescription))
                }
            }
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
                emit(
                    .videoOptions(
                        .scan(
                            device,
                            audio: session.outputs.contains(where: { $0 === audioSamples })
                                && audioSamples.connection(with: .audio) != nil,
                            stabilization: videoFrames.connection(with: .video)?.preferredVideoStabilizationMode
                                ?? .off)))
            }
            emit(
                .format(
                    live: options.video ? options.live : photos.isLivePhotoCaptureSupported,
                    maxCapture: maxAvailable,
                    fps: fps.isFinite && fps > 0 ? Int((1 / fps).rounded()) : 0,
                    shortEdge: Int(dimensions?.height ?? 0)))
            emit(
                .started(
                    raw: !options.video && !photos.availableRawPhotoPixelFormatTypes.isEmpty,
                    flash: options.video ? device?.hasTorch == true : device?.hasFlash == true))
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
        #if os(iOS)
            // Request full buffers for recording, not the automatically reduced
            // preview buffers a photo session can supply.
            if o.video {
                videoFrames.automaticallyConfiguresOutputBufferDimensions = false
                videoFrames.deliversPreviewSizedOutputBuffers = false
            } else {
                videoFrames.automaticallyConfiguresOutputBufferDimensions = true
            }
        #endif
        guard session.canAddOutput(videoFrames) else { throw CameraProblem.noCamera }
        session.addOutput(videoFrames)
        if o.video {
            if o.sound && session.canAddOutput(audioSamples) { session.addOutput(audioSamples) }
        } else {
            guard session.canAddOutput(photos) else { throw CameraProblem.noCamera }
            session.addOutput(photos)
        }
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
                let options = VideoCapabilities.supportedModes(source)
                let target = VideoModeOption.best(in: options, request: o)
                let custom = target != nil && session.canSetSessionPreset(.inputPriority)
                if custom { session.sessionPreset = .inputPriority }
                try source.lockForConfiguration()
                if custom, let target { source.activeFormat = source.formats[target.formatIndex] }
                let current = source.activeFormat
                let requested = custom ? (target?.range ?? .sdr) : .sdr
                let frameRate = custom ? (target?.fps ?? o.fps) : o.fps
                if let space = requested.colorSpace, current.supportedColorSpaces.contains(space) {
                    source.activeColorSpace = space
                }
                if current.isGlobalToneMappingSupported && requested == .sdr {
                    source.isGlobalToneMappingEnabled = o.globalMapping
                }
                if current.videoSupportedFrameRateRanges.contains(where: {
                    $0.minFrameRate <= Double(frameRate) && Double(frameRate) <= $0.maxFrameRate
                }) {
                    let interval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
                    source.activeVideoMinFrameDuration = interval
                    source.activeVideoMaxFrameDuration = interval
                }
                source.unlockForConfiguration()
                if let link = videoFrames.connection(with: .video) {
                    if link.isVideoStabilizationSupported {
                        let mode = VideoCapabilities.stabilizationModes[min(3, max(0, o.stabilization))]
                        link.preferredVideoStabilizationMode =
                            current.isVideoStabilizationModeSupported(mode) ? mode : .off
                    }
                }
            }
        #endif
        for output in session.outputs {
            guard let link = output.connection(with: .video) else { continue }
            if link.isVideoMirroringSupported {
                link.automaticallyAdjustsVideoMirroring = false
                link.isVideoMirrored = o.front && o.mirror
            }
        }
        #if os(iOS)
            let tenBit = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            let preferTen =
                o.video && source.activeColorSpace != .sRGB
                && videoFrames.availableVideoPixelFormatTypes.contains(tenBit)
            videoFrames.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: preferTen ? tenBit : kCVPixelFormatType_32BGRA
            ]
        #endif
        applyRotation()
        frames.async { [self] in pacer = PreviewPacer() }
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
                if flash, !usesMax, !live, device?.hasFlash == true, photos.supportedFlashModes.contains(.on) {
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
    public func captureVideoStill(_ settings: VideoTakeSettings) {
        control.async { [self] in
            guard !movieInProgress, selected?.video == true, session.isRunning else {
                emit(.problem(Resources.text("video.not-ready", "The camera is not ready."))); return
            }
            frames.async { [self] in
                guard requestedStill == nil, take == nil else {
                    emit(.problem(CameraProblem.busy.localizedDescription)); return
                }
                let token = UUID()
                requestedStill = (token, settings)
                frames.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, self.requestedStill?.id == token else { return }
                    self.requestedStill = nil
                    self.emit(.problem(Resources.text("error.video-unavailable.message", "Camera unavailable.")))
                }
            }
        }
    }
    public func record(_ settings: VideoTakeSettings) {
        control.async { [self] in
            guard !movieInProgress, session.isRunning, selected?.video == true,
                videoFrames.connection(with: .video) != nil
            else {
                emit(.problem(Resources.text("video.not-ready", "The camera is not ready.")))
                return
            }
            do {
                let writer = try VideoTake(settings)
                if selected?.lockWhiteBalance == true, let device, device.isWhiteBalanceModeSupported(.locked) {
                    try device.lockForConfiguration()
                    balanceWasAutomatic = device.whiteBalanceMode != .locked
                    device.whiteBalanceMode = .locked
                    device.unlockForConfiguration()
                }
                let token = UUID()
                recordingID = token; closingMovie = false; hasStarted = false
                frames.async { [self] in
                    take = writer
                    takeIdentity = token
                }
                if settings.live {
                    control.asyncAfter(deadline: .now() + VideoTakeSettings.liveDuration + 3) { [weak self] in
                        guard let self, self.recordingID == token else { return }
                        self.endTake()
                    }
                }
                control.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self, self.recordingID == token, !self.hasStarted, !self.closingMovie else { return }
                    self.endTake()
                }
            } catch { emit(.problem(error.localizedDescription)) }
        }
    }
    public func stopRecording() {
        control.async { [self] in endTake() }
    }
    private func endTake() {
        guard let id = recordingID, !closingMovie else { return }
        closingMovie = true
        frames.async { [self] in
            guard let writer = take, takeIdentity == id else { return }
            take = nil; takeIdentity = nil
            Task {
                do {
                    let clip = try await writer.finish()
                    control.async { [self] in complete(id, clip: clip, failure: nil) }
                } catch {
                    control.async { [self] in complete(id, clip: nil, failure: error.localizedDescription) }
                }
            }
        }
    }
    private func complete(_ token: UUID, clip: CapturedMovie?, failure: String?) {
        guard recordingID == token else { return }
        recordingID = nil; closingMovie = false; hasStarted = false
        if balanceWasAutomatic, let device, device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance),
            (try? device.lockForConfiguration()) != nil
        {
            device.whiteBalanceMode = .continuousAutoWhiteBalance
            device.unlockForConfiguration()
        }
        balanceWasAutomatic = false
        applyRotation()
        if let clip {
            emit(.movie(clip))
        } else {
            emit(.recording(false))
            emit(.problem(failure ?? CameraProblem.cannotRender.localizedDescription))
        }
        resumeIfNeeded()
    }
    private func rejectTake(_ error: Error) {
        guard let id = takeIdentity else { return }
        take?.cancel()
        take = nil; takeIdentity = nil
        control.async { [self] in complete(id, clip: nil, failure: error.localizedDescription) }
    }
}

extension CameraSessionManager: AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate
{
    public func captureOutput(
        _ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        if output === audioSamples {
            do { try take?.audio(buffer) } catch { rejectTake(error) }
            return
        }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard let pixel = CMSampleBufferGetImageBuffer(buffer) else { return }
        autoreleasepool {
            let due = pacer.accepts(time.seconds)
            if let still = requestedStill {
                requestedStill = nil
                do {
                    let frame = try VideoStill(buffer: pixel, settings: still.settings)
                    emit(.videoStill(frame))
                } catch { emit(.problem(error.localizedDescription)) }
            }
            if let take, let id = takeIdentity {
                let wasStarted = take.started
                do {
                    let accepted = try take.video(
                        pixel, time: time, preview: due ? { [self] frame in showPreview(frame) } : nil)
                    guard accepted else {
                        if take.liveProgress == 1 {
                            control.async { [self] in if recordingID == id { endTake() } }
                        }
                        return
                    }
                    if !wasStarted {
                        let isMovie = take.liveProgress == nil
                        control.async { [self] in
                            guard recordingID == id, !closingMovie else { return }
                            hasStarted = true
                            if isMovie { emit(.recording(true)) }
                        }
                    }
                    if let fraction = take.liveProgress {
                        if due || fraction >= 1 { emit(.liveProgress(fraction)) }
                        if fraction >= 1 {
                            control.async { [self] in if recordingID == id { endTake() } }
                        }
                    }
                } catch { rejectTake(error) }
                return
            }
            guard due else { return }
            let input = resizePreview(CIImage(cvPixelBuffer: pixel))
            let renderer = FilmRenderer.shared
            let preview = (try? renderer.process(input, recipe: recipe, preview: true, time: time.seconds)) ?? input
            showPreview(preview)
        }
    }
    private func resizePreview(_ frame: CIImage) -> CIImage {
        let scale = min(1, 1080 / max(frame.extent.width, frame.extent.height))
        return frame.transformed(by: .init(scaleX: scale, y: scale))
    }
    private func showPreview(_ frame: CIImage) {
        if let image = try? FilmRenderer.shared.cgImage(resizePreview(frame)) { emit(.frame(image)) }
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
