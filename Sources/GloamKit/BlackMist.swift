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
        func luma(_ input: CIImage) -> CIImage {
            let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
            return input.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": weights, "inputGVector": weights, "inputBVector": weights,
                ])
        }
        func scaled(_ input: CIImage, _ gain: Double, bias: Double = 0) -> CIImage {
            input.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
                ])
        }
        func smooth(_ input: CIImage, _ lo: Double, _ hi: Double) -> CIImage {
            let normalized = scaled(input, 1 / (hi - lo), bias: -lo / (hi - lo)).applyingFilter("CIColorClamp")
            let cubic = CIVector(x: 0, y: 0, z: 3, w: -2)
            return normalized.applyingFilter(
                "CIColorPolynomial",
                parameters: [
                    "inputRedCoefficients": cubic, "inputGreenCoefficients": cubic, "inputBlueCoefficients": cubic,
                ])
        }
        func multiply(_ a: CIImage, _ b: CIImage) -> CIImage {
            a.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: b])
        }
        func power(_ a: CIImage, _ exponent: Double) -> CIImage {
            a.applyingFilter("CIGammaAdjust", parameters: ["inputPower": exponent])
        }
        func add(_ a: CIImage, _ b: CIImage) -> CIImage {
            // Add light, not alpha. Core Image otherwise normalizes RGB by
            // the accumulated opacity when the next color filter runs.
            a.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b])
                .settingAlphaOne(in: extent)
        }
        let y = luma(image).applyingFilter("CIColorClamp")
        let dark = y.applyingFilter("CIColorInvert")

        // Preserve local detail selectively where the base is dark.
        let micro = blur(image, max(1.2, diagonal * 0.0025))
        let detail = image.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: micro])
            .applyingFilter("CIMaximumComponent")
        let protected = scaled(
            multiply(smooth(detail, 0.004, 0.02), power(dark, response.shadowPower)),
            response.shadowProtection)
        let amount = scaled(protected, -1, bias: response.micro).applyingFilter("CIColorClamp")
        let softened = micro.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: amount,
            ])

        // Only over-threshold light feeds the wide bands. Suppress the
        // narrow halo inside the light source and limit added luminance.
        let excess = scaled(y, 5, bias: -4).applyingFilter("CIColorClamp")
        let bright = multiply(image, excess)
        let outside = power(smooth(y, 0.7, 0.8).applyingFilter("CIColorInvert"), 0.65)
        let glow = blur(bright, max(6, diagonal * 0.01), by: reduction)
        let haze = blur(bright, max(14, diagonal * 0.035), by: reduction * 2)
        let scattered = add(scaled(multiply(glow, outside), response.bloom), scaled(haze, response.veil))
        let headroom = scaled(dark, 0.4)
        let relative = scaled(luma(scattered), 1, bias: 0.000001)
            .applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: headroom])
            .applyingFilter("CIColorClamp")
        let weight = multiply(power(dark, 0.85), relative)
        return add(softened, multiply(scattered, weight)).applyingFilter("CIColorClamp").cropped(to: extent)
    }
}
