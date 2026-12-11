@preconcurrency import AVFoundation
import CoreImage
import Foundation

/// A video keeps its track's aspect and audio. Apply the same colour recipe to each frame.
public enum MovieLab {
    public static func develop(
        _ input: URL, recipe: Recipe, into roll: PhotoRoll, keepSource: Bool = false, range: VideoRange = .sdr
    ) async throws -> Shot {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let filter: Recipe = {
            var r = recipe
            r.border = false
            r.dateStamp = false
            return r
        }()
        try await render(input, recipe: filter, output: temporary)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: temporary))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        let cover = try await generator.image(at: .zero).image
        let details = try await MovieDetails.read(temporary, range: range)
        return try await roll.save(
            movie: temporary, thumbnail: CIImage(cgImage: cover), recipe: filter, source: keepSource ? input : nil,
            details: details)
    }

    static func render(_ input: URL, recipe filter: Recipe, output temporary: URL) async throws {
        let asset = AVURLAsset(url: input)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
        else {
            throw CameraProblem.cannotRender
        }
        let renderer = FilmRenderer.shared
        exporter.outputURL = temporary
        exporter.outputFileType = .mov
        let filtering = AVVideoComposition(asset: asset) { request in
            do {
                let image = try renderer.process(
                    request.sourceImage, recipe: filter, preview: true, time: request.compositionTime.seconds)
                request.finish(with: image, context: renderer.context)
            } catch { request.finish(with: error) }
        }
        if let sized = filtering.mutableCopy() as? AVMutableVideoComposition, filter.crop.ratio != nil {
            let target = filter.crop.area(in: CGRect(origin: .zero, size: filtering.renderSize))
            sized.renderSize = CGSize(width: floor(target.width / 2) * 2, height: floor(target.height / 2) * 2)
            exporter.videoComposition = sized
        } else {
            exporter.videoComposition = filtering
        }
        try Task.checkCancellation()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { c.resume() }
        }
        try Task.checkCancellation()
        guard exporter.status == .completed else { throw exporter.error ?? CameraProblem.cannotRender }
    }
}
