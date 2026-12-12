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
    public var bounds: ClosedRange<Int> { Self.tone.contains(self) ? -100...100 : 0...100 }
    public var neutral: Int {
        switch self {
        case .grain, .intensity: return 100
        case .shadowGrain: return 35
        case .vignette: return 18
        default: return 0
        }
    }
    public var unitsPerTick: Int { bounds.lowerBound < 0 ? 5 : 3 }
    public func position(_ r: Recipe) -> Int {
        let v: Double
        switch self {
        case .exposure: v = r.ev / 2
        case .temperature: v = r.temperature
        case .tint: v = r.tint
        case .highlights: v = r.highlights / 0.9
        case .shadows: v = r.shadows / (r.shadows < 0 ? 0.6 : 0.9)
        case .contrast: v = (r.contrast - 1) / (r.contrast < 1 ? 0.45 : 0.6)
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
        return max(bounds.lowerBound, min(bounds.upperBound, Int((v * 100).rounded())))
    }
    public func set(_ raw: Int, in r: inout Recipe) {
        let v = Double(max(bounds.lowerBound, min(bounds.upperBound, raw))) / 100
        switch self {
        case .exposure: r.ev = v * 2
        case .temperature: r.temperature = v
        case .tint: r.tint = v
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
    private var original: CIImage?
    private let renderer = FilmRenderer.shared
    public init() {}
    public func render(url: URL, recipe: Recipe, date: Date, compare: Bool = false, tracking: Bool = false) throws
        -> CGImage
    {
        try Task.checkCancellation()
        let source: CIImage
        let flash = compare ? nil : recipe.flashBalance
        if let cached = original, cachedURL == url, cachedFlash == flash, cachedGeometry == recipe.negativeGeometry
        {
            source = cached
        } else {
            let decoded = try renderer.developSource(
                url, maxSide: 1800, flash: flash, geometry: recipe.negativeGeometry)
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
            original = source; cachedURL = url; cachedFlash = flash; cachedGeometry = recipe.negativeGeometry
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
