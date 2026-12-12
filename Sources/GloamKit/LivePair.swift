@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Re-attach the still frame marker after the movie's color pass. The final mux copies
/// the compressed samples and does not run a second video encode.
public enum LivePair {
    public static func develop(
        photo: Data, movie: URL, stillTime: CMTime, recipe: Recipe, into roll: PhotoRoll, keepOriginal: Bool
    ) async throws -> Shot {
        let date = Date()
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let graded = dir.appendingPathComponent("Graded.mov")
        let paired = dir.appendingPathComponent("Live.mov")
        var style = recipe
        style.dateStamp = false
        style.border = false
        try await MovieLab.render(movie, recipe: style, output: graded)
        try await tagMovie(graded, output: paired, identifier: id, time: stillTime)
        return try await roll.saveLive(
            photo: photo, movie: paired, identifier: id, recipe: style, date: date, keepOriginal: keepOriginal)
    }

    static func writeStill(_ image: CGImage, to url: URL, identifier: String, properties: [CFString: Any] = [:])
        throws
    {
        guard
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CameraProblem.failedToSave }
        var details = properties
        details[kCGImagePropertyMakerAppleDictionary] = ["17": identifier]
        details[kCGImageDestinationLossyCompressionQuality] = 0.96
        CGImageDestinationAddImage(destination, image, details as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CameraProblem.failedToSave }
    }
    static func tagMovie(
        _ source: URL, output: URL, identifier: String, time: CMTime, fps: Int = 30,
        fixedDuration: CMTime? = nil
    ) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw CameraProblem.cannotDecode }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        if fixedDuration != nil { writer.movieTimeScale = LivePhotoTiming.timescale }
        let content = AVMutableMetadataItem()
        content.identifier = .quickTimeMetadataContentIdentifier
        content.value = identifier as NSString
        content.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [content]
        var streams = [(AVAssetReaderTrackOutput, AVAssetWriterInput)]()
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first else {
                if type == .video { throw CameraProblem.cannotDecode }
                continue
            }
            let format = try await track.load(.formatDescriptions).first
            let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let mux = AVAssetWriterInput(mediaType: type, outputSettings: nil, sourceFormatHint: format)
            if type == .video {
                mux.transform = try await track.load(.preferredTransform)
                if fixedDuration != nil { mux.mediaTimeScale = LivePhotoTiming.timescale }
            }
            guard reader.canAdd(samples), writer.canAdd(mux) else { throw CameraProblem.cannotRender }
            reader.add(samples); writer.add(mux); streams.append((samples, mux))
        }
        let key = "com.apple.quicktime.still-image-time"
        let description: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/" + key,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8,
        ]
        var hint: CMMetadataFormatDescription?
        guard
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [description] as CFArray, formatDescriptionOut: &hint) == 0
        else { throw CameraProblem.cannotRender }
        let markers = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: hint)
        if fixedDuration != nil { markers.mediaTimeScale = LivePhotoTiming.timescale }
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: markers)
        guard writer.canAdd(markers) else { throw CameraProblem.cannotRender }
        writer.add(markers)
        guard writer.startWriting(), reader.startReading() else {
            throw writer.error ?? reader.error ?? CameraProblem.cannotRender
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        writer.startSession(atSourceTime: .zero)
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = NSNumber(value: Int8(0))
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        let rate = CMTimeScale(min(120, max(1, fps)))
        let frame = CMTime(value: 1, timescale: rate)
        let range: CMTimeRange
        if let end = fixedDuration {
            guard time.isNumeric, time >= .zero, time < end else { throw CameraProblem.cannotRender }
            range = CMTimeRange(start: time, duration: min(frame, end - time))
        } else {
            let seconds = min(
                max(0, duration - frame.seconds), max(0, time.seconds.isFinite ? time.seconds : duration / 2))
            range = CMTimeRange(start: CMTime(seconds: seconds, preferredTimescale: 600), duration: frame)
        }
        guard adaptor.append(AVTimedMetadataGroup(items: [item], timeRange: range)) else {
            throw CameraProblem.failedToSave
        }
        markers.markAsFinished()
        var lastProgress = Date()
        while !streams.isEmpty {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else {
                throw writer.error ?? reader.error ?? CameraProblem.failedToSave
            }
            var advanced = false
            for i in streams.indices.reversed() {
                let (samples, mux) = streams[i]
                guard mux.isReadyForMoreMediaData else { continue }
                advanced = true
                if let sample = samples.copyNextSampleBuffer() {
                    guard mux.append(sample) else { throw writer.error ?? CameraProblem.failedToSave }
                } else {
                    mux.markAsFinished(); streams.remove(at: i)
                }
            }
            if advanced {
                lastProgress = Date()
            } else {
                guard Date().timeIntervalSince(lastProgress) < 12 else { throw CameraProblem.failedToSave }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CameraProblem.cannotDecode }
        if let end = fixedDuration { writer.endSession(atSourceTime: end) }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CameraProblem.failedToSave }
    }
}
