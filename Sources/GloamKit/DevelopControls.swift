import Foundation
import CoreImage

/// Integer ruler positions are presentation units. Raw development parameters stay in the recipe.
public enum DevelopControl: String, Identifiable, CaseIterable, Sendable {
    case exposure, temperature, tint, highlights, shadows, contrast, blackPoint, whitePoint, vibrance, negative
    case sharpness, shadowGrain, mist, grain, vignette, halation, diffusion, lightLeak, dust, intensity
    public var id: String { rawValue }
    public static let tone: [DevelopControl] = [
        .exposure, .temperature, .tint, .highlights, .shadows, .contrast, .blackPoint, .whitePoint, .vibrance,
        .negative,
    ]

    public static func textures(_ camera: CameraStyle) -> [Self] {
        switch camera.id {
        case "CCD2008": return [.sharpness]
        case "FX", "CCD12": return [.sharpness, .shadowGrain, .halation]
        case "GRD": return [.sharpness, .shadowGrain, .diffusion]
        case "HF20": return [.sharpness]
        case "T3", "U2", "GHALF", "G1", "M72": return [.sharpness, .shadowGrain]
        default: return [.sharpness]
        }
    }
    public var bounds: ClosedRange<Int> {
        switch self {
        case .temperature: return -70...70
        case .blackPoint, .whitePoint: return -50...50
        default: return Self.tone.contains(self) ? -100...100 : 0...100
        }
    }
    public var maximumPosition: Int { bounds.upperBound }
    public func displayValue(_ position: Int) -> String {
        let step = min(bounds.upperBound, max(bounds.lowerBound, position))
        return self == .temperature ? String(5500 + 50 * step) + "K" : String(step)
    }
    public var neutral: Int {
        switch self {
        case .grain, .intensity: return 100
        case .shadowGrain: return 35
        case .vignette: return 18
        default: return 0
        }
    }
    public var unitsPerTick: Int {
        max(1, Int((Double(bounds.upperBound - bounds.lowerBound) / 40).rounded()))
    }
    public func position(_ r: Recipe) -> Int {
        let v: Double
        switch self {
        case .exposure: v = r.effectiveExposure / 5
        case .temperature: v = r.displayedTemperature
        case .tint: v = r.displayedTint
        case .highlights: v = r.highlights / 0.9
        case .shadows: v = r.shadowDial
        case .contrast: v = r.contrastDial
        case .blackPoint: v = (r.blackPoint ?? 0) / 0.15
        case .whitePoint: v = ((r.whitePoint ?? 1) - 1) / 0.25
        case .vibrance: v = r.vibrance ?? 0
        case .negative: v = (r.negativeExposure ?? 0) / 2
        case .sharpness: v = r.sharpness / r.maximumSharpness
        case .shadowGrain: v = (r.shadowGrain ?? 0.7) / 2
        case .mist: v = r.mist
        case .grain: v = r.grain
        case .vignette: v = r.vignette
        case .halation: v = r.halation ?? 0
        case .diffusion: v = (r.diffusion ?? 0) / 2
        case .lightLeak: v = r.leak ?? 0
        case .dust: v = r.dust ?? 0
        case .intensity: v = r.strength
        }
        guard v.isFinite else { return neutral }
        return Int((min(1, max(bounds.lowerBound < 0 ? -1 : 0, v)) * Double(maximumPosition)).rounded())
    }
    public func set(_ raw: Int, in r: inout Recipe) {
        let v = Double(max(bounds.lowerBound, min(bounds.upperBound, raw))) / Double(maximumPosition)
        switch self {
        case .exposure: r.ev = v * 5; r.captureMeter = nil
        case .temperature: r.editTemperature(v)
        case .tint: r.editTint(v)
        case .highlights: r.highlights = v * 0.9
        case .shadows: r.shadows = v * (v < 0 ? 0.6 : 0.9)
        case .contrast: r.contrast = 1 + v * (v < 0 ? 0.45 : 0.6)
        case .blackPoint: r.blackPoint = v * 0.15
        case .whitePoint: r.whitePoint = 1 + v * 0.25
        case .vibrance: r.vibrance = v
        case .negative: r.negativeExposure = v * 2
        case .sharpness: r.sharpness = v * r.maximumSharpness
        case .shadowGrain: r.shadowGrain = v * 2
        case .mist: r.mist = v
        case .grain: r.grain = v
        case .vignette: r.vignette = v
        case .halation: r.halation = v
        case .diffusion: r.diffusion = v * 2
        case .lightLeak: r.leak = v
        case .dust: r.dust = v
        case .intensity: r.strength = v
        }
    }
}

/// Serializes preview renders and keeps one decoded input. An old job never overwrites a newer preview.
public actor EditPreview {
    private var cachedURL: URL?
    private var cachedFlash: FlashBalance?
    private var cachedGeometry: NegativeGeometry?
    private var cachedRaw: RawDevelopment?
    private var original: CIImage?
    private let renderer = FilmRenderer.shared
    public init() {}
    public func render(url: URL, recipe: Recipe, date: Date, compare: Bool = false, tracking: Bool = false) throws
        -> CGImage
    {
        try Task.checkCancellation()
        let source: CIImage
        let flash = compare ? nil : recipe.flashBalance
        let raw = compare || url.pathExtension.lowercased() != "dng" ? nil : recipe.negativeSettings
        if let cached = original, cachedURL == url, cachedFlash == flash, cachedGeometry == recipe.negativeGeometry,
            cachedRaw == raw
        {
            source = cached
        } else {
            let decoded = try renderer.developSource(
                url, maxSide: 1800, flash: flash, geometry: recipe.negativeGeometry, recipe: compare ? nil : recipe)
            // Materialize the decoded RAW once, without quantizing the picture to an 8-bit JPEG.
            if url.pathExtension.lowercased() == "dng",
                let pixels = renderer.context.createCGImage(
                    decoded, from: decoded.extent, format: .RGBAh,
                    colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
            {
                source = CIImage(cgImage: pixels)
            } else {
                source = decoded
            }
            original = source; cachedURL = url; cachedFlash = flash; cachedGeometry = recipe.negativeGeometry;
            cachedRaw = raw
        }
        try Task.checkCancellation()
        if compare {
            return try renderer.cgImage(source.cropped(to: recipe.renderArea(in: source.extent)))
        }
        // Reuse the same developed frame during scrubbing. Only the working image
        // is reduced, never the held original or the final rendering.
        let longest = max(source.extent.width, source.extent.height)
        let frame: CIImage
        if tracking && longest > 960 {
            let factor = 960 / longest
            frame = source.transformed(by: .init(scaleX: factor, y: factor))
        } else {
            frame = source
        }
        let image = try renderer.process(frame, recipe: recipe, date: date)
        try Task.checkCancellation()
        return try renderer.cgImage(image)
    }
}
