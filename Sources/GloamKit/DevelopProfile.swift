import Foundation
import CoreImage

/// Generation parameters precede the film table. These belong to the
/// profile, separately from the user's editable white balance and shadows.
struct DevelopProfile {
    let warmth, tint, shadow, black, vibrance: Double
    private init(
        _ warmth: Double, _ tint: Double, _ shadow: Double = 0, _ black: Double = 0, _ vibrance: Double = 0
    ) {
        self.warmth = warmth
        self.tint = tint
        self.shadow = shadow
        self.black = black
        self.vibrance = vibrance
    }
    static func lookup(_ id: String) -> Self? {
        switch id {
        case "CCD2008.IP5": return Self(7.83, 8.46, 0, 0.35)
        case "FX.NC": return Self(-23, 8, 0.15, 0, 6)
        case "FX.NCR": return Self(-20, 0, 0, 0, 10)
        case "FX.NN": return Self(0, 0, 0.05)
        case "T3.U400L": return Self(10, 7, 0.15, 0, 5)
        case "U2.C100": return Self(5, 3, 0.12, 0, 7)
        case "U2.CP200": return Self(0, -10, 0, 0, 2)
        default: return nil
        }
    }
    func apply(_ source: CIImage) -> CIImage {
        var image = source
        if shadow != 0 {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputHighlightAmount": 1, "inputShadowAmount": shadow,
                ])
        }
        if black != 0 {
            let low = black * 0.15
            image = FilmSignal.scale(image, 1 / (1 - low), bias: -low / (1 - low)).applyingFilter("CIColorClamp")
        }
        if warmth != 0 || tint != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500 + 25 * warmth, y: 0.95 * tint),
                ])
        }
        if vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: [kCIInputAmountKey: vibrance / 100])
        }
        return image
    }
}

extension Recipe {
    var usesSensorResponse: Bool {
        opticalModel == .pipeline && (processingRevision == 2 || processingRevision == 3)
    }
    var defaultContrast: Double {
        guard usesSensorResponse && filmID.hasPrefix("CCD2008.") else { return 1 }
        return 1 - 0.10 * 0.45
    }
}

extension FilmRenderer {
    /// Convert linear luminance to normalized CIE L* before looking up
    /// the recovered points. All entries are per-film scans.
    private static func grainRamp(_ points: [(Double, Double)]) -> CIImage {
        FilmSignal.curve { y in
            let lightness = y > 216.0 / 24389.0 ? (116 * cbrt(y) - 16) / 100 : y * 24389 / 2700
            guard let upper = points.firstIndex(where: { $0.0 >= lightness }) else { return points.last!.1 }
            if upper == 0 { return points[0].1 }
            let a = points[upper - 1], b = points[upper]
            return a.1 + (b.1 - a.1) * (lightness - a.0) / (b.0 - a.0)
        }
    }
    private static let ccdWeight = grainRamp([(0, 0), (0.17, 0.5), (0.41, 0.2), (1, 0)])
    private static let halfWeight = grainRamp([(0.05, 0), (0.51, 1.41), (1, 0.18)])
    private static let u2Weight = grainRamp([(0.1, 0), (0.41, 1.08), (1, 0.18)])
    private static let highBWWeight = grainRamp([(0, 0.54), (0.5, 1.05), (1, 0.18)])

    static func grainWeight(film: String) -> CIImage? {
        switch film {
        case "CCD2008.R51", "CCD2008.IP5", "CCD2008.Z110": return ccdWeight
        case "GHALF.50D", "GHALF.250D", "GHALF.500T": return halfWeight
        case "U2.C100": return u2Weight
        case "GRD.HIBW": return highBWWeight
        default: return nil
        }
    }

    func grainScan(_ source: CIImage, texture: CIImage, strength: Double, weight: CIImage) -> CIImage {
        func gamma(_ image: CIImage, _ exponent: Double) -> CIImage {
            image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": exponent])
        }
        let base = gamma(source, 1 / 2.2)
        let light = gamma(texture, 1 / 2.2)
        let result = light.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: base])
        let opacity = FilmSignal.scale(FilmSignal.map(source, through: weight), strength).applyingFilter(
            "CIColorClamp")
        return gamma(FilmSignal.mix(base, result, mask: opacity), 2.2).cropped(to: source.extent)
    }
}

extension FilmRenderer {
    /// The radial profiles protect highlights and deep shadows differently.
    /// Precompute the tone response, then multiply by the spatial lens mask.
    private static func edgeCurve(density: Double, highlights: Double) -> CIImage {
        func step(_ value: Double, _ left: Double, _ right: Double) -> Double {
            let t = max(0, min(1, (value - left) / (right - left)))
            return t * t * (3 - 2 * t)
        }
        return FilmSignal.curve { y in
            let shadow = 1 - step(y, 0.04, 0.28)
            let bright = step(y, 0.62, 0.96)
            let mid = 1 - max(0.45 * shadow, highlights * bright)
            let attenuation = density * (0.55 + 0.35 * mid) * (1 - highlights * bright)
            return min(0.98, attenuation) * (1 - (0.05 + 0.50 * 0.08))
        }
    }
    private static let compactFalloff = edgeCurve(density: 0.72, highlights: 0.7)
    private static let standardFalloff = edgeCurve(density: 0.50, highlights: 0.7)
    private static let cinemaFalloff = edgeCurve(density: 0.72, highlights: 0.55)

    func lensFalloff(_ image: CIImage, mask: CIImage, gain: Double, profile: String) -> CIImage {
        let curve: CIImage
        let vibrance: Double
        var adjusted = image
        switch profile {
        case "CCD2008.R51":
            curve = Self.compactFalloff
            vibrance = 13.31
            adjusted = blend(FilmSignal.rgb(image, 0.96, 1, 1.06), over: image, amount: 0.12)
        case "GHALF.50D":
            curve = Self.cinemaFalloff
            vibrance = 3
        default:
            curve = Self.standardFalloff
            vibrance = 0
        }
        if vibrance > 0 {
            adjusted = adjusted.applyingFilter("CIVibrance", parameters: [kCIInputAmountKey: vibrance / 100])
        }
        let light = FilmSignal.scale(FilmSignal.map(image, through: curve), -1, bias: 1)
        let edge = FilmSignal.multiply(adjusted, light)
        let coverage = FilmSignal.scale(mask, gain).applyingFilter("CIColorClamp")
        return FilmSignal.mix(image, edge, mask: coverage)
    }
}
