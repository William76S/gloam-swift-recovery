import Foundation
import ImageIO
import CoreImage
import UniformTypeIdentifiers

/// Preserve photographic settings without propagating a device serial number,
/// source file name, embedded thumbnail or GPS block into the processed JPEG.
public struct PhotoMetadata: Equatable, Codable, Sendable {
    public var model: String?
    public var focalLength: Double?
    public var equivalentMM: Int?
    public var shutter: Double?
    public var aperture: Double?
    public var iso: Int?
    public var flash: Int?
    public var compensation: Double?
    public var time: String?
    public var zoom: Double?
    public var front: Bool?
    public var mirrored: Bool?

    public init(data: Data, zoom: Double? = nil, front: Bool? = nil, mirrored: Bool? = nil) {
        self.zoom = zoom
        self.front = front
        self.mirrored = mirrored
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil),
            let fields = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return }
        let tiff = fields[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = fields[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func value(_ key: CFString) -> Double? {
            guard let n = exif[key] as? NSNumber, n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        model = (tiff[kCGImagePropertyTIFFModel] as? String).map { String($0.prefix(80)) }
        focalLength = value(kCGImagePropertyExifFocalLength)
        equivalentMM = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.intValue
        shutter = value(kCGImagePropertyExifExposureTime)
        aperture = value(kCGImagePropertyExifFNumber)
        if shutter == nil, let av = value(kCGImagePropertyExifShutterSpeedValue), (-30...30).contains(av) {
            shutter = exp2(-av)
        }
        if aperture == nil, let av = value(kCGImagePropertyExifApertureValue), (-10...30).contains(av) {
            aperture = exp2(av / 2)
        }
        iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
        if iso == nil, let speed = value(kCGImagePropertyExifISOSpeed), let number = Int(exactly: speed), number > 0
        {
            iso = number
        }
        flash = (exif[kCGImagePropertyExifFlash] as? NSNumber)?.intValue
        compensation = value(kCGImagePropertyExifExposureBiasValue)
        if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String, date.count == 19 { time = date }
    }
    mutating func fillMissingExposure(from data: Data) {
        guard shutter == nil || aperture == nil || iso == nil || flash == nil || model == nil else { return }
        let negative = PhotoMetadata(data: data)
        shutter = shutter ?? negative.shutter
        aperture = aperture ?? negative.aperture
        iso = iso ?? negative.iso
        flash = flash ?? negative.flash
        model = model ?? negative.model
    }
    public var captureDate: Date? {
        guard let time else { return nil }
        return Self.formatter().date(from: time)
    }
    private static func formatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }
    func properties(date: Date, recipe: Recipe) -> [CFString: Any] {
        var exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: time ?? Self.formatter().string(from: date)
        ]
        if let focalLength { exif[kCGImagePropertyExifFocalLength] = focalLength }
        if let equivalentMM { exif[kCGImagePropertyExifFocalLenIn35mmFilm] = equivalentMM }
        if let shutter { exif[kCGImagePropertyExifExposureTime] = shutter }
        if let aperture { exif[kCGImagePropertyExifFNumber] = aperture }
        if let iso { exif[kCGImagePropertyExifISOSpeedRatings] = [iso] }
        if let flash { exif[kCGImagePropertyExifFlash] = flash }
        if let compensation { exif[kCGImagePropertyExifExposureBiasValue] = compensation }
        if let zoom, zoom >= 1 { exif[kCGImagePropertyExifDigitalZoomRatio] = zoom }
        var tiff: [CFString: Any] = [
            kCGImagePropertyTIFFSoftware: "Gloam",
            kCGImagePropertyTIFFImageDescription: recipe.camera.name + " / " + recipe.film.name,
        ]
        if let model { tiff[kCGImagePropertyTIFFModel] = model }
        return [
            kCGImagePropertyExifDictionary: exif, kCGImagePropertyTIFFDictionary: tiff,
            kCGImagePropertyOrientation: 1,
        ]
    }
}

extension FilmRenderer {
    public static func isRawImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let name = CGImageSourceGetType(source), let type = UTType(name as String)
        else { return false }
        return type.conforms(to: .rawImage)
    }

    func rawSource(
        _ raw: CIRAWFilter?, maxSide: Int? = nil, flash: FlashBalance? = nil, geometry: NegativeGeometry? = nil,
        development: RawDevelopment? = nil
    ) throws -> CIImage {
        guard let raw else { throw CameraProblem.rawUnavailable }
        development?.selectDecoder(raw)
        let size = raw.nativeSize
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
            throw CameraProblem.rawUnavailable
        }
        let nativeScale = development?.scaleFactor ?? 1
        if let maxSide {
            raw.scaleFactor = min(nativeScale, Float(max(1, CGFloat(maxSide)) / max(size.width, size.height)))
        } else if development?.scaleFactor != nil {
            raw.scaleFactor = nativeScale
        }
        if let flash {
            raw.neutralTemperature = flash.temperature
            raw.neutralTint = flash.tint
        }
        if let code = geometry?.orientation, let orientation = CGImagePropertyOrientation(rawValue: code) {
            raw.orientation = orientation
        }
        development?.apply(to: raw)
        raw.isDraftModeEnabled = false
        guard let source = raw.outputImage, !source.extent.isEmpty, !source.extent.isInfinite else {
            throw CameraProblem.rawUnavailable
        }
        return geometry?.apply(to: source, decoded: raw.orientation) ?? source
    }

    func rawSource(_ data: Data, flash: FlashBalance? = nil, development: RawDevelopment? = nil) throws -> CIImage {
        guard data.count > 8 else { throw CameraProblem.rawUnavailable }
        return try rawSource(
            CIRAWFilter(imageData: data, identifierHint: "com.adobe.raw-image"), flash: flash,
            development: development)
    }

    /// A TIFF original has no simulation, crop, border, grain or time stamp.
    public func writeOriginalTIFF(from url: URL, to target: URL) throws {
        let source = try developSource(url)
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        try context.writeTIFFRepresentation(of: source, to: target, format: .RGBA16, colorSpace: rgb, options: [:])
    }
}
