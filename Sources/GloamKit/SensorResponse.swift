import CoreImage
import Foundation

/// Luma, chroma, edge and sampling terms from CCDSamplingParams.
struct SensorResponse {
    let acutance, radius, chroma, chromaRadius: Double
    let falseColor, spread, texture, textureRadius, jitter, noise, opacity: Double
    private init(
        _ acutance: Double, _ radius: Double, _ chroma: Double, _ chromaRadius: Double,
        _ falseColor: Double, _ spread: Double, _ texture: Double, _ textureRadius: Double,
        _ jitter: Double, _ noise: Double, _ opacity: Double
    ) {
        self.acutance = acutance; self.radius = radius; self.chroma = chroma; self.chromaRadius = chromaRadius
        self.falseColor = falseColor; self.spread = spread; self.texture = texture;
        self.textureRadius = textureRadius
        self.jitter = jitter; self.noise = noise; self.opacity = opacity
    }
    static func profile(_ id: String) -> Self? {
        switch id {
        case "CCD2008.R51": return Self(0.42, 0.85, 0.36, 1.35, 0.3, 0.92, 0.92, 2.05, 0.85, 0.105, 0.78)
        case "CCD2008.IP5", "CCD2008.Z110":
            return Self(0.8, 0.75, 0.62, 1.6, 0.04, 0.55, 0.18, 0.9, 0.72, 0.045, 0.05)
        case "CCD12.BLUE", "CCD12.SKIN", "CCD12.STD":
            return Self(0.32, 0.95, 0.2, 1.1, 0.06, 0.65, 0.18, 1.2, 0.12, 0.03, 0.32)
        case "GHALF.50D", "GHALF.250D", "GHALF.500T":
            return Self(0.46, 1.26694, 0.36, 1.35, 0.3, 0.92, 0.92, 2.05, 0.52, 0.05, 0.28)
        default: return nil
        }
    }

    private typealias Signal = FilmSignal

    /// Generate a fixed local sample field. A redraw of the same photograph
    /// must never move an edge or change the noise pattern.
    private static let field: CIImage = {
        var seed: UInt32 = 4_752_031
        var bytes = [UInt8]()
        bytes.reserveCapacity(256 * 256 * 4)
        for _ in 0..<(256 * 256) {
            for _ in 0..<3 {
                seed = 1_664_525 &* seed &+ 1_013_904_223
                bytes.append(UInt8(seed >> 24))
            }
            bytes.append(255)
        }
        return CIImage(
            bitmapData: Data(bytes), bytesPerRow: 1024, size: CGSize(width: 256, height: 256),
            format: .RGBA8, colorSpace: nil
        ).samplingNearest()
            .transformed(by: .init(scaleX: 1 / 0.72, y: 1 / 0.72)).applyingFilter("CIAffineTile")
    }()

    private struct Edges {
        let y, peak, gradient: CIImage
        init(_ image: CIImage) {
            let luma = Signal.luma(image)
            y = luma
            peak = luma.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 1]).cropped(
                to: luma.extent)
            func squaredSlope(dx: Double, dy: Double) -> CIImage {
                let a = Signal.shifted(luma, x: dx, y: dy), b = Signal.shifted(luma, x: -dx, y: -dy)
                let delta = a.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: b])
                return Signal.multiply(delta, delta)
            }
            gradient = Signal.add(squaredSlope(dx: 1, dy: 0), squaredSlope(dx: 0, dy: 1))
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.5])
        }
    }

    /// Keep pixel displacements in proportion when rendering a smaller
    /// preview. The reference edge is an estimate for reduced-size inputs.
    private func referenceScale(_ image: CIImage) -> CGFloat {
        max(0.125, min(1, max(image.extent.width, image.extent.height) / 3264))
    }

    private func phase(_ image: CIImage) -> CIImage {
        let spread = self.spread * referenceScale(image)
        let red = Signal.rgb(Signal.shifted(image, x: spread), 1, 0, 0)
        let green = Signal.rgb(Signal.shifted(image, y: -spread), 0, 1, 0)
        let blue = Signal.rgb(Signal.shifted(image, x: -spread), 0, 0, 1)
        return Signal.add(Signal.add(red, green), blue)
    }

    /// Luminance and chrominance use different blur radii. Restore the
    /// intended luminance after averaging chroma across adjacent samples.
    private func sampled(_ image: CIImage, edges: Edges, renderer: FilmRenderer, includeNoise: Bool) -> CIImage {
        let scale = referenceScale(image)
        let sharpened = image.clampedToExtent().applyingFilter(
            "CIUnsharpMask",
            parameters: [kCIInputRadiusKey: radius * scale, kCIInputIntensityKey: acutance]
        ).cropped(to: image.extent)
        let low = renderer.blend(Signal.blur(image, chromaRadius * scale), over: image, amount: chroma)
        let luminanceDelta = Signal.add(Signal.luma(sharpened), Signal.scale(Signal.luma(low), -1))
        var output = Signal.add(low, luminanceDelta)
        let contour = Signal.smooth(edges.gradient, 0.018, 0.26)
        let phaseDifference = Signal.add(phase(image), Signal.scale(image, -1))
        output = Signal.add(output, Signal.multiply(phaseDifference, Signal.scale(contour, falseColor)))
        let shadow = Signal.smooth(edges.y, 0.56, 0.96).applyingFilter("CIColorInvert")
        let darkSide = Signal.multiply(shadow, Signal.smooth(edges.peak, 0.48, 0.94))
        let detail = Signal.multiply(Signal.scale(contour, texture), Signal.scale(darkSide, 0.65, bias: 0.35))
        let field = Self.field.cropped(to: image.extent)
        if includeNoise {
            let offset = image.clampedToExtent().applyingFilter(
                "CIDisplacementDistortion",
                parameters: ["inputDisplacementImage": field, "inputScale": jitter * 2 * scale]
            ).cropped(to: image.extent)
            output = Signal.mix(output, offset, mask: Signal.scale(detail, 0.22))
        }
        let coarse = Signal.blur(image, textureRadius * scale)
        let softened = renderer.blend(coarse, over: output, amount: 0.58)
        let difference = Signal.add(Signal.luma(output), Signal.scale(Signal.luma(coarse), -1))
        let response = Signal.add(softened, Signal.scale(difference, 0.42))
        output = Signal.mix(output, response, mask: Signal.scale(detail, 0.24))
        if includeNoise {
            let variation = Signal.scale(field, 1, bias: -0.5).applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: 1.45, y: 0.35, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0.45, y: 1.13, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0.45, y: -0.22, z: 0.85, w: 0),
                ])
            output = Signal.add(output, Signal.multiply(variation, Signal.scale(detail, noise * sqrt(scale))))
        }
        return renderer.blend(output, over: image, amount: opacity).cropped(to: image.extent)
    }

    /// Blue fringing is restricted to edges bordering a strong light source.
    private func fringe(_ image: CIImage, edges: Edges, renderer: FilmRenderer) -> CIImage {
        let factor = referenceScale(image)
        let bright = Signal.smooth(edges.peak, 0.92, 1.05)
        let side = Signal.scale(Signal.smooth(edges.y, 0.92, 1.05), -0.42, bias: 1)
        let edge = Signal.smooth(Signal.scale(edges.gradient, 7.2), 0.02, 0.92)
        let seed = Signal.multiply(Signal.multiply(bright, edge), side)
        let spread = Signal.add(
            Signal.blur(seed, 1.18 * factor), Signal.scale(Signal.blur(seed, 5.9 * factor), 0.64))
        let receiving = Signal.scale(Signal.smooth(edges.y, 0.82, 1), -0.72, bias: 1)
        let halo = Signal.multiply(Signal.shifted(spread, x: 1.1 * factor, y: -0.64 * factor), receiving)
        let tint = Signal.rgb(halo, 0.008 * 0.91, 0, 1.18 * 0.91 * factor)
        let screen = tint.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        let lighter = Signal.add(image, Signal.scale(tint, 0.35))
        return renderer.blend(screen, over: lighter, amount: 0.65)
    }

    private func separateColors(_ source: CIImage, strong: Bool) -> CIImage {
        let extent = source.extent, radius = max(1, hypot(extent.width, extent.height) / 2)
        func radial(_ offset: Double) -> CIImage {
            let factor = 1 + offset * referenceScale(source) / radius
            let t = CGAffineTransform(
                a: factor, b: 0, c: 0, d: factor, tx: extent.midX * (1 - factor), ty: extent.midY * (1 - factor))
            return source.clampedToExtent().transformed(by: t).cropped(to: extent)
        }
        let rg = Signal.add(Signal.rgb(strong ? radial(-0.473214) : source, 1, 0, 0), Signal.rgb(source, 0, 1, 0))
        return Signal.add(rg, Signal.rgb(radial(strong ? -4.07031 : -0.25), 0, 0, 1))
    }

    func render(_ input: CIImage, style: Recipe, renderer: FilmRenderer) -> CIImage {
        guard opacity > 0.001 else { return input }
        let r51 = style.filmID == "CCD2008.R51"
        let edges = Edges(input)
        let includeNoise = style.camera.id != "CCD2008" || style.useCCDNoise != false
        var image = sampled(input, edges: edges, renderer: renderer, includeNoise: includeNoise)
        if style.camera.id == "CCD2008" { image = separateColors(image, strong: r51) }
        if r51 {
            image = fringe(image, edges: edges, renderer: renderer)
            let area = image.extent
            let sampling = referenceScale(image)
            let pixels = image.clampedToExtent().applyingFilter(
                "CIPixellate",
                parameters: [
                    kCIInputScaleKey: max(1, 2.445 * sampling),
                    kCIInputCenterKey: CIVector(x: area.midX, y: area.midY),
                ]
            )
            .cropped(to: area)
            image = renderer.blend(pixels, over: image, amount: 0.45 * sampling)
        }
        return renderer.blend(image.applyingFilter("CIColorClamp"), over: input, amount: style.strength)
    }
}
