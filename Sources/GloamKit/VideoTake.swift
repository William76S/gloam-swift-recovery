import Foundation
import CoreImage
import CoreMedia
@preconcurrency import AVFoundation
import VideoToolbox

/// HF20 writes one still marker on the first accepted frame in [1.5, 3).
/// Keep the capture timestamp through the encode and metadata pass. Rounding
/// a frame at 1.499 s up to an index at 1.5 s selects the wrong picture.
enum LivePhotoTiming {
    static let seconds: Int64 = 3
    static let duration = CMTime(value: seconds, timescale: 1)
    static let photoWindow = 1.5..<duration.seconds
    // Common time base for 25, 30 and 60 fps, including subframe offsets.
    static let timescale: CMTimeScale = 60_000
}

/// Record on the capture clock. A repeated sample never advances the timeline,
/// and a late sample leaves a gap instead of speeding up the rest of the clip.
public struct VideoOutputClock: Sendable {
    public let fps: Int
    public private(set) var origin: CMTime?
    public private(set) var lastIndex: Int64 = -1
    public private(set) var frames = 0
    private var lastLiveOffset: CMTime?
    public init(fps: Int) { self.fps = max(1, min(120, fps)) }
    public mutating func accept(_ time: CMTime) -> CMTime? {
        guard time.isNumeric, time.seconds.isFinite else { return nil }
        let first = origin ?? time
        let position = CMTimeConvertScale(time - first, timescale: CMTimeScale(fps), method: .roundHalfAwayFromZero)
        guard position.isNumeric, position.value > lastIndex else { return nil }
        if origin == nil { origin = first }
        lastIndex = position.value
        frames += 1
        return first + position
    }
    mutating func acceptLive(_ time: CMTime) -> CMTime? {
        guard time.isNumeric, time.seconds.isFinite else { return nil }
        let start = origin ?? time
        let delta = time - start
        guard delta.isNumeric, delta >= .zero, delta < LivePhotoTiming.duration else { return nil }
        let offset = CMTimeConvertScale(delta, timescale: LivePhotoTiming.timescale, method: .roundTowardZero)
        guard offset.isNumeric, lastLiveOffset.map({ offset > $0 }) ?? true else { return nil }
        let bucket = CMTimeConvertScale(offset, timescale: CMTimeScale(fps), method: .roundHalfAwayFromZero)
        origin = start
        lastLiveOffset = offset
        lastIndex = min(Int64(fps) * LivePhotoTiming.seconds - 1, bucket.value)
        frames += 1
        return start + offset
    }
    public var end: CMTime? {
        guard let origin else { return nil }
        return origin + CMTime(value: lastIndex + 1, timescale: CMTimeScale(fps))
    }
}

public struct VideoTakeSettings: Sendable {
    public let recipe: Recipe
    public let fps: Int
    public let range: VideoRange
    public let audio: Bool
    public let keepSource: Bool
    public let live: Bool
    public static let liveDuration: Double = LivePhotoTiming.duration.seconds
    public let date: Date
    public let front: Bool
    public let mirrored: Bool
    public let zoom: Double
    public init(
        recipe: Recipe, fps: Int, range: VideoRange, audio: Bool, keepSource: Bool, date: Date = Date(),
        front: Bool = false, mirrored: Bool = false, zoom: Double = 1, live: Bool = false
    ) {
        var style = recipe
        style.border = false; style.dateStamp = false; style.leak = nil; style.dust = nil
        style.rawZoom = nil; style.rawDevelopment = false; style.appleProRAW = false
        self.recipe = style
        self.fps = max(1, min(fps, 120))
        self.range = range
        self.audio = audio
        self.keepSource = keepSource
        self.live = live
        self.date = date
        self.front = front
        self.mirrored = front && mirrored
        self.zoom = zoom
    }
}

private final class CaptureFiles: Sendable {
    let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Gloam-Movie-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
}

/// Keeps both movie files alive until the roll's atomic publish has finished.
public final class CapturedMovie: Sendable {
    private let files: CaptureFiles
    public let processed: URL
    public let source: URL?
    public let settings: VideoTakeSettings
    public let frameCount: Int
    public let droppedFrames: Int
    public let sourceFailed: Bool
    public let liveFrame: VideoStill?
    private let liveCompleted: Bool
    fileprivate init(
        files: CaptureFiles, processed: URL, source: URL?, settings: VideoTakeSettings, clock: VideoOutputClock,
        frame: VideoStill?, liveCompleted: Bool
    ) {
        self.files = files; self.processed = processed; self.source = source; self.settings = settings
        frameCount = clock.frames
        droppedFrames = max(0, Int(clock.lastIndex) + 1 - clock.frames)
        sourceFailed = settings.keepSource && !settings.live && source == nil
        liveFrame = frame
        self.liveCompleted = liveCompleted
    }
    public func save(into roll: PhotoRoll) async throws -> Shot {
        defer { withExtendedLifetime(files) {} }
        var details = try await MovieDetails.read(processed, range: settings.range)
        details.front = settings.front
        details.mirrored = settings.mirrored
        details.zoom = settings.zoom
        details.droppedFrames = droppedFrames
        details.requestedFPS = settings.fps
        details.outputRange = .sdr
        try Task.checkCancellation()
        if settings.live {
            guard liveCompleted, let frame = liveFrame, LivePhotoTiming.photoWindow.contains(frame.seconds),
                abs(details.duration - VideoTakeSettings.liveDuration) < 0.001
            else { throw CameraProblem.cannotRender }
            let id = UUID().uuidString
            let movie = files.folder.appendingPathComponent(id + ".mov")
            defer { try? FileManager.default.removeItem(at: movie) }
            let marker = CMTime(seconds: frame.seconds, preferredTimescale: LivePhotoTiming.timescale)
            try await LivePair.tagMovie(
                processed, output: movie, identifier: id, time: marker, fps: settings.fps,
                fixedDuration: LivePhotoTiming.duration)
            details.pairingIdentifier = id
            details.photoTimeSeconds = frame.seconds
            try Task.checkCancellation()
            return try await roll.publishFrame(frame, pair: movie, identifier: id, details: details)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: processed))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        let cover = try await generator.image(at: .zero).image
        try Task.checkCancellation()
        return try await roll.save(
            movie: processed, thumbnail: CIImage(cgImage: cover), recipe: settings.recipe, date: settings.date,
            source: source, details: details)
    }
}

private final class MovieStream {
    let writer: AVAssetWriter
    let video: AVAssetWriterInput
    let audio: AVAssetWriterInput?
    let pixels: AVAssetWriterInputPixelBufferAdaptor
    let size: CGSize
    private(set) var audioClosed = false
    private var writtenAudioTime: CMTime?
    private let space = CGColorSpace(name: CGColorSpace.itur_709)!
    init(url: URL, settings: VideoTakeSettings, buffer: CVPixelBuffer, raw: Bool) throws {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let output = raw ? full : settings.recipe.crop.area(in: full)
        let width = Int(output.width / 2) * 2, height = Int(output.height / 2) * 2
        guard width >= 2, height >= 2 else { throw CameraProblem.cannotRender }
        size = CGSize(width: width, height: height)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let tenBit =
            raw
            && (format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let codec: AVVideoCodecType = tenBit || max(width, height) > 1920 ? .hevc : .h264
        let rate = Double(width * height * settings.fps) * (raw ? 0.28 : 0.18)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: min(150_000_000, max(800_000, Int(rate))),
            AVVideoExpectedSourceFrameRateKey: settings.fps, AVVideoMaxKeyFrameIntervalKey: settings.fps,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if tenBit { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel }
        var options: [String: Any] = [
            AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoCodecKey: codec,
            AVVideoCompressionPropertiesKey: compression,
        ]
        if !raw {
            options[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        } else if settings.range == .hlgHDR && tenBit {
            options[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        var hint: CMVideoFormatDescription?
        if raw {
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &hint)
        }
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        guard writer.canApply(outputSettings: options, forMediaType: .video) else {
            throw CameraProblem.cannotRender
        }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: options, sourceFormatHint: hint)
        video.expectsMediaDataInRealTime = true
        video.mediaTimeScale = settings.live ? LivePhotoTiming.timescale : CMTimeScale(settings.fps * 100)
        if settings.live { writer.movieTimeScale = LivePhotoTiming.timescale }
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: raw ? format : kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        pixels = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: video, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(video) else { throw CameraProblem.cannotRender }
        writer.add(video)
        if settings.audio {
            let sound = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96000,
                ])
            sound.expectsMediaDataInRealTime = true
            guard writer.canAdd(sound) else { throw CameraProblem.cannotRender }
            writer.add(sound)
            audio = sound
        } else {
            audio = nil
        }
    }
    func begin(_ time: CMTime) throws {
        guard writer.startWriting() else { throw writer.error ?? CameraProblem.failedToSave }
        writer.startSession(atSourceTime: time)
    }
    func draw(_ image: CIImage, time: CMTime, renderer: FilmRenderer) throws -> CVPixelBuffer {
        guard let pool = pixels.pixelBufferPool else { throw CameraProblem.cannotRender }
        var target: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else {
            throw CameraProblem.cannotRender
        }
        let rect = CGRect(origin: .zero, size: size)
        renderer.context.render(image, to: target, bounds: rect, colorSpace: space)
        guard pixels.append(target, withPresentationTime: time) else {
            throw writer.error ?? CameraProblem.failedToSave
        }
        return target
    }
    func sound(_ sample: CMSampleBuffer) throws {
        guard let audio, !audioClosed, audio.isReadyForMoreMediaData else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if let previous = writtenAudioTime, time <= previous { return }
        guard audio.append(sample) else { throw writer.error ?? CameraProblem.failedToSave }
        writtenAudioTime = time
    }
    func endAudio() {
        guard !audioClosed else { return }
        audioClosed = true
        if writer.status == .writing { audio?.markAsFinished() }
    }
    func seal(end: CMTime) throws {
        guard writer.status == .writing else { throw writer.error ?? CameraProblem.failedToSave }
        writer.endSession(atSourceTime: end)
        video.markAsFinished(); endAudio()
    }
    func cancel() { if writer.status == .writing { writer.cancelWriting() } }
    deinit { cancel() }
}

/// The capture callback queue owns a take. Neither camera buffers nor rendered
/// frames are retained in an unbounded queue while the encoder is busy.
public final class VideoTake {
    private let settings: VideoTakeSettings
    private let files: CaptureFiles
    private var primary: MovieStream?
    private var original: MovieStream?
    private var clock: VideoOutputClock
    private var finished = false
    private var muted = false
    private var frame: VideoStill?
    private var passedLiveEnd = false
    public var liveProgress: Double? {
        guard settings.live, let origin = clock.origin, let end = clock.end else { return nil }
        if passedLiveEnd { return 1 }
        return min(1, max(0, (end - origin).seconds / VideoTakeSettings.liveDuration))
    }
    private var sourceSize: CGSize = .zero
    public var started: Bool { clock.frames > 0 }
    public init(_ settings: VideoTakeSettings) throws {
        self.settings = settings
        files = try CaptureFiles()
        clock = VideoOutputClock(fps: settings.fps)
    }

    @discardableResult public func video(_ buffer: CVPixelBuffer, time: CMTime, preview: ((CIImage) -> Void)? = nil)
        throws -> Bool
    {
        guard !finished, liveProgress != 1 else { return false }
        if settings.live, let start = clock.origin, time.isNumeric, time - start >= LivePhotoTiming.duration {
            // A late callback closes the window without adding a frame beyond it.
            passedLiveEnd = true
            return false
        }
        var next = clock
        let accepted = settings.live ? next.acceptLive(time) : next.accept(time)
        guard let stamp = accepted, let origin = next.origin else { return false }
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        if primary == nil {
            let sink = try MovieStream(
                url: files.folder.appendingPathComponent(UUID().uuidString + ".mov"), settings: settings,
                buffer: buffer, raw: false)
            try sink.begin(origin)
            primary = sink; sourceSize = size
            if settings.keepSource && !settings.live {
                do {
                    let clean = try MovieStream(
                        url: files.folder.appendingPathComponent(UUID().uuidString + ".mov"), settings: settings,
                        buffer: buffer, raw: true)
                    try clean.begin(origin)
                    original = clean
                } catch { original = nil }
            }
        }
        guard let sink = primary, sink.writer.status == .writing else {
            throw primary?.writer.error ?? CameraProblem.failedToSave
        }
        guard size == sourceSize, sink.video.isReadyForMoreMediaData else {
            if !started { primary?.cancel(); original?.cancel(); primary = nil; original = nil }
            return false
        }
        let renderer = FilmRenderer.shared
        let source = CIImage(cvPixelBuffer: buffer)
        let seconds = (stamp - origin).seconds
        let image = try renderer.process(source, recipe: settings.recipe, preview: true, time: seconds)
        let target = try sink.draw(image, time: stamp, renderer: renderer)
        let display = CIImage(cvPixelBuffer: target)
        preview?(display)
        // Keep the first still as a fallback only. It cannot be used as
        // the timed marker if no eligible frame arrived in the second half.
        if settings.live
            && (frame == nil
                || (LivePhotoTiming.photoWindow.contains(seconds)
                    && (frame?.seconds ?? 0) < LivePhotoTiming.photoWindow.lowerBound))
        {
            frame = try VideoStill(source: source, processed: display, seconds: seconds, settings: settings)
        }
        if let clean = original {
            if clean.writer.status != .writing || (!started && !clean.video.isReadyForMoreMediaData) {
                clean.cancel(); original = nil
            } else if clean.video.isReadyForMoreMediaData
                && !clean.pixels.append(buffer, withPresentationTime: stamp)
            {
                clean.cancel(); original = nil
            }
        }
        clock = next
        return true
    }
    public func audio(_ buffer: CMSampleBuffer) throws {
        guard !finished, !muted, let origin = clock.origin, CMSampleBufferDataIsReady(buffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard time.isNumeric, time >= origin else { return }
        if settings.live && time - origin >= LivePhotoTiming.duration { return }
        try primary?.sound(buffer)
        do { try original?.sound(buffer) } catch { original?.cancel(); original = nil }
    }
    public func silence() {
        guard !finished else { return }
        muted = true
        primary?.endAudio(); original?.endAudio()
    }
    public func cancel() {
        guard !finished else { return }
        finished = true; primary?.cancel(); original?.cancel()
    }
    public func finish() async throws -> CapturedMovie {
        guard !finished, let sink = primary, let last = clock.end, let start = clock.origin else {
            throw CameraProblem.cannotRender
        }
        let complete = liveProgress == 1
        let end = complete ? start + LivePhotoTiming.duration : last
        finished = true
        try sink.seal(end: end)
        if let clean = original {
            do { try clean.seal(end: end) } catch { clean.cancel(); original = nil }
        }
        await sink.writer.finishWriting()
        guard sink.writer.status == .completed else {
            original?.cancel(); throw sink.writer.error ?? CameraProblem.failedToSave
        }
        if let clean = original {
            await clean.writer.finishWriting()
            if clean.writer.status != .completed { original = nil }
        }
        return CapturedMovie(
            files: files, processed: sink.writer.outputURL, source: original?.writer.outputURL, settings: settings,
            clock: clock, frame: frame, liveCompleted: complete)
    }
}
