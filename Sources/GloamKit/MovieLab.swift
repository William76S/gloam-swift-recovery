@preconcurrency import AVFoundation
import CoreImage
import Foundation

/// A video keeps its track's aspect and audio. Apply the same colour recipe to each frame.
public enum MovieLab {
    public static func develop(_ input: URL, recipe: Recipe, into roll: PhotoRoll) async throws -> Shot {
        let asset = AVURLAsset(url: input)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
        else {
            throw CameraProblem.cannotRender
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let filter: Recipe = {
            var r = recipe
            r.crop = .full
            r.dateStamp = false
            return r
        }()
        let renderer = FilmRenderer.shared
        exporter.outputURL = temporary
        exporter.outputFileType = .mov
        exporter.videoComposition = AVVideoComposition(asset: asset) { request in
            do {
                let image = try renderer.process(request.sourceImage, recipe: filter, preview: true)
                request.finish(with: image, context: renderer.context)
            } catch { request.finish(with: error) }
        }
        try Task.checkCancellation()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { c.resume() }
        }
        try Task.checkCancellation()
        guard exporter.status == .completed else { throw exporter.error ?? CameraProblem.cannotRender }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: temporary))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        let cover = try await generator.image(at: .zero).image
        return try await roll.save(movie: temporary, thumbnail: CIImage(cgImage: cover), recipe: filter)
    }
}
