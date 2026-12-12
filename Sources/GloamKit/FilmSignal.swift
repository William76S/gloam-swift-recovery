import CoreImage
import Foundation

/// Scalar operations shared by lens and sensor effects. Inputs and masks are
/// opaque working-space images. No intermediate UIImage or 8-bit round trip.
enum FilmSignal {
    static func luma(_ source: CIImage) -> CIImage {
        let y = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        return source.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": y, "inputGVector": y, "inputBVector": y,
            ])
    }

    static func scale(_ image: CIImage, _ value: Double, bias: Double = 0) -> CIImage {
        rgb(image, value, value, value, bias: bias)
    }
    static func rgb(_ image: CIImage, _ r: Double, _ g: Double, _ b: Double, bias: Double = 0) -> CIImage {
        image.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
            ])
    }
    static func smooth(_ image: CIImage, _ lo: Double, _ hi: Double) -> CIImage {
        let normalized = scale(image, 1 / (hi - lo), bias: -lo / (hi - lo)).applyingFilter("CIColorClamp")
        let cubic = CIVector(x: 0, y: 0, z: 3, w: -2)
        return normalized.applyingFilter(
            "CIColorPolynomial",
            parameters: [
                "inputRedCoefficients": cubic, "inputGreenCoefficients": cubic, "inputBlueCoefficients": cubic,
            ])
    }
    static func multiply(_ a: CIImage, _ b: CIImage) -> CIImage {
        a.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: b])
    }
    static func add(_ a: CIImage, _ b: CIImage) -> CIImage {
        // Core Image adds alpha as well as color in CIAdditionCompositing.
        a.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b])
            .settingAlphaOne(in: a.extent)
    }
    static func mix(_ base: CIImage, _ layer: CIImage, mask: CIImage) -> CIImage {
        layer.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: base,
            ]
        ).cropped(to: base.extent)
    }
    static func blur(_ image: CIImage, _ radius: Double) -> CIImage {
        image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(
            to: image.extent)
    }
    static func shifted(_ image: CIImage, x: CGFloat = 0, y: CGFloat = 0) -> CIImage {
        image.clampedToExtent().transformed(by: .init(translationX: x, y: y)).cropped(to: image.extent)
    }

    /// A one-dimensional table, sampled at linear luminance. Gamma,
    /// perceptual lightness and interpolation are evaluated only at creation.
    static func curve(_ value: (Double) -> Double) -> CIImage {
        let size = 4096
        var samples = [SIMD4<Float>]()
        samples.reserveCapacity(size)
        for i in 0..<size {
            let v = Float(value(Double(i) / Double(size - 1)))
            samples.append(SIMD4(v, v, v, 1))
        }
        let data = samples.withUnsafeBytes { Data($0) }
        return CIImage(
            bitmapData: data, bytesPerRow: size * MemoryLayout<SIMD4<Float>>.stride,
            size: CGSize(width: size, height: 1), format: .RGBAf, colorSpace: nil)
    }

    static func map(_ source: CIImage, through curve: CIImage) -> CIImage {
        luma(source).applyingFilter("CIColorMap", parameters: ["inputGradientImage": curve])
    }
}
