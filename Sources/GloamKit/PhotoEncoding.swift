import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Store the format and compression used for the current revision. On
/// earlier records the HEIC flag described the original imported file.
struct PhotoEncoding: Codable, Equatable, Sendable {
    var heic: Bool
    var quality: Double
    init(heic: Bool = false, quality: Double? = nil) {
        self.heic = heic
        if let quality, quality.isFinite {
            self.quality = min(1, max(0, quality))
        } else {
            self.quality = heic ? 0.88 : PhotoRoll.captureJPEGQuality
        }
    }
}

extension Shot {
    public var isHEIC: Bool {
        encoding?.heic ?? (heic == true && revision == nil)
    }
}

extension FilmRenderer {
    func encodePhoto(_ image: CIImage, as encoding: PhotoEncoding, properties: [CFString: Any]) throws -> Data {
        if !encoding.heic { return try jpeg(image, quality: encoding.quality, properties: properties) }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil)
        else { throw CameraProblem.cannotRender }
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = encoding.quality
        CGImageDestinationAddImage(target, try cgImage(image), options as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CameraProblem.cannotRender }
        return data as Data
    }
}

extension PhotoRoll {
    public static let captureJPEGQuality = 0.83
    public func setAlbumWidth(pixels: CGFloat) {
        guard pixels.isFinite, pixels >= 3, pixels <= 16384 else { return }
        thumbnailSide = ceil(pixels / 3)
    }
    func savePreview(_ image: CIImage, at url: URL) throws {
        let bounds = image.extent
        let factor = min(1, thumbnailSide / max(bounds.width, bounds.height))
        let limit = CGRect(x: 0, y: 0, width: ceil(bounds.width * factor), height: ceil(bounds.height * factor))
        let renderer = FilmRenderer.shared
        let preview = renderer.stretch(image, to: limit)
        try renderer.jpeg(preview, quality: Self.captureJPEGQuality).write(to: url)
    }

    /// Share the original encoded bytes whenever the destination accepts
    /// them. An explicitly requested JPEG must contain actual JPEG data.
    nonisolated func writeJPEG(_ shot: Shot, to url: URL) throws {
        let source = output(shot)
        if !shot.isHEIC { try FileManager.default.copyItem(at: source, to: url); return }
        try autoreleasepool {
            let renderer = FilmRenderer.shared
            let frame = try renderer.developSource(source)
            let props = shot.metadata?.properties(date: shot.date, recipe: shot.recipe) ?? [:]
            try renderer.jpeg(frame, quality: Self.captureJPEGQuality, properties: props).write(to: url)
        }
    }
}
