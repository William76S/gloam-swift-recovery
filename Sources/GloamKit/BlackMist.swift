import CoreImage
import Foundation

public enum MistQuality: String, Codable, Sendable {
    case preview, balanced, high
}

/// The six lens markings select five independent controls. Intermediate
/// strengths can also occur in manually adjusted, imported recipes.
struct MistResponse {
    let micro, bloom, veil, shadowProtection, shadowPower: Double

    init(_ level: Double) {
        let steps = TextureGrades.mist.levels
        let index = steps.firstIndex(where: { level <= $0 }) ?? steps.count - 1
        let lower = index == 0 ? 0 : steps[index - 1]
        let t = max(0, min(1, (level - lower) / (steps[index] - lower)))
        func interpolate(_ values: [Double], startingAt off: Double = 0) -> Double {
            let start = index == 0 ? off : values[index - 1]
            return start + (values[index] - start) * t
        }
        micro = interpolate([0.04, 0.06, 0.08, 0.12, 0.16, 0.22])
        bloom = interpolate([0.04, 0.06, 0.08, 0.12, 0.18, 0.26])
        veil = interpolate([0.025, 0.038, 0.05, 0.08, 0.12, 0.16])
        shadowProtection = interpolate([0.30, 0.38, 0.45, 0.60, 0.70, 0.80])
        shadowPower = interpolate([1, 1.05, 1.1, 1.2, 1.3, 1.4], startingAt: 1)
    }
}

extension FilmRenderer {
    /// Process linear RGB in three bands. All intermediate masks are opaque
    /// grayscale images so the compositing operations preserve premultiplication.
    func blackMist(_ image: CIImage, strength: Double, quality: MistQuality) -> CIImage {
        guard strength.isFinite, strength > 0 else { return image }
        let response = MistResponse(strength)
        let extent = image.extent
        let diagonal = hypot(extent.width, extent.height)
        let reduction: CGFloat = quality == .preview ? 4 : 2
        func blur(_ input: CIImage, _ radius: CGFloat, by factor: CGFloat = 1) -> CIImage {
            let small = input.transformed(by: .init(scaleX: 1 / factor, y: 1 / factor))
            let out = small.clampedToExtent().applyingFilter(
                "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius / factor])
            return out.transformed(by: .init(scaleX: factor, y: factor)).cropped(to: extent)
        }
        func power(_ a: CIImage, _ exponent: Double) -> CIImage {
            a.applyingFilter("CIGammaAdjust", parameters: ["inputPower": exponent])
        }
        let y = FilmSignal.luma(image).applyingFilter("CIColorClamp")
        let dark = y.applyingFilter("CIColorInvert")

        // Preserve local detail selectively where the base is dark.
        let micro = blur(image, max(1.2, diagonal * 0.0025))
        let detail = image.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: micro])
            .applyingFilter("CIMaximumComponent")
        let protected = FilmSignal.scale(
            FilmSignal.multiply(FilmSignal.smooth(detail, 0.004, 0.02), power(dark, response.shadowPower)),
            response.shadowProtection)
        let amount = FilmSignal.scale(protected, -1, bias: response.micro).applyingFilter("CIColorClamp")
        let softened = micro.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: amount,
            ])

        // Only over-threshold light feeds the wide bands. Suppress the
        // narrow halo inside the light source and limit added luminance.
        let excess = FilmSignal.scale(y, 5, bias: -4).applyingFilter("CIColorClamp")
        let bright = FilmSignal.multiply(image, excess)
        let outside = power(FilmSignal.smooth(y, 0.7, 0.8).applyingFilter("CIColorInvert"), 0.65)
        let glow = blur(bright, max(6, diagonal * 0.01), by: reduction)
        let haze = blur(bright, max(14, diagonal * 0.035), by: reduction * 2)
        let scattered = FilmSignal.add(
            FilmSignal.scale(FilmSignal.multiply(glow, outside), response.bloom),
            FilmSignal.scale(haze, response.veil))
        let headroom = FilmSignal.scale(dark, 0.4)
        let relative = FilmSignal.scale(FilmSignal.luma(scattered), 1, bias: 0.000001)
            .applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: headroom])
            .applyingFilter("CIColorClamp")
        let weight = FilmSignal.multiply(power(dark, 0.85), relative)
        return FilmSignal.add(softened, FilmSignal.multiply(scattered, weight)).applyingFilter("CIColorClamp")
            .cropped(to: extent)
    }
}
