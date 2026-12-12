import Foundation
import CoreImage
@preconcurrency import AVFoundation

/// A still and its companion come from the same video stream, with the same
/// crop and color pass. Only the optional editable source is ungraded.
public struct VideoStill: Sendable {
    public let display: CGImage
    public let clean: Data?
    public let seconds: Double
    public let settings: VideoTakeSettings
    public init(buffer: CVPixelBuffer, settings: VideoTakeSettings, seconds: Double = 0) throws {
        let source = CIImage(cvPixelBuffer: buffer)
        let processed = try FilmRenderer.shared.process(
            source, recipe: settings.recipe, preview: true, time: seconds)
        try self.init(source: source, processed: processed, seconds: seconds, settings: settings)
    }
    init(source: CIImage, processed: CIImage, seconds: Double, settings: VideoTakeSettings) throws {
        let renderer = FilmRenderer.shared
        let bounds = processed.extent
        let even = CGRect(
            x: bounds.minX, y: bounds.minY, width: floor(bounds.width / 2) * 2, height: floor(bounds.height / 2) * 2
        )
        guard !even.isEmpty else { throw CameraProblem.cannotRender }
        display = try renderer.cgImage(processed.cropped(to: even))
        clean = settings.keepSource ? try renderer.jpeg(source, quality: 0.99) : nil
        self.seconds = seconds
        self.settings = settings
    }
}

extension PhotoRoll {
    public func saveVideoStill(_ frame: VideoStill) throws -> Shot {
        try publishFrame(frame, pair: nil, identifier: nil, details: nil)
    }
    func publishFrame(_ frame: VideoStill, pair: URL?, identifier: String?, details: MovieDetails?) throws -> Shot {
        let options = frame.settings
        let stamp = options.date.addingTimeInterval(frame.seconds)
        var meta = PhotoMetadata(
            data: frame.clean ?? Data(), zoom: options.zoom, front: options.front, mirrored: options.mirrored)
        meta.model = options.recipe.camera.name
        let shot = Shot(
            id: UUID(), date: stamp, recipe: options.recipe, kind: pair == nil ? .photo : .livePhoto,
            hasOriginal: frame.clean != nil, hasRaw: false, metadata: meta, movieDetails: details)
        let processed = CIImage(cgImage: frame.display)
        let properties = meta.properties(date: stamp, recipe: options.recipe)
        return try store(shot, previewImage: processed) { directory in
            let photo = directory.appendingPathComponent("Photo.jpg")
            if let pair, let identifier {
                try LivePair.writeStill(frame.display, to: photo, identifier: identifier, properties: properties)
                try FileManager.default.copyItem(at: pair, to: directory.appendingPathComponent("Live.mov"))
            } else {
                try FilmRenderer.shared.jpeg(processed, quality: 0.96, properties: properties).write(to: photo)
            }
            if let clean = frame.clean { try clean.write(to: directory.appendingPathComponent("Original.image")) }
        }
    }
}
