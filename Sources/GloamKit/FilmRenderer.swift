import Foundation
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

public final class FilmRenderer: @unchecked Sendable {
    public static let shared = FilmRenderer()
    public let context: CIContext
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let lock = NSLock()
    private var tables = [String: ColorCube]()
    private var grainTiles = [String: CIImage]()

    public init(software: Bool = false) {
        var options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if software { options[.useSoftwareRenderer] = true }
        context = CIContext(options: options)
    }

    public func cube(_ name: String) throws -> ColorCube {
        guard !name.contains("/"), !name.contains("..") else { throw CameraProblem.missingResource }
        lock.lock()
        defer { lock.unlock() }
        if let cached = tables[name] { return cached }
        let result = try ColorCube(file: Resources.root.appendingPathComponent("LUTs/" + name + ".cube"))
        tables[name] = result
        return result
    }

    private func tile(_ film: Film) -> CIImage? {
        let file: String
        switch film.id.split(separator: ".").first {
        case "T3": file = film.id == "T3.400TX" ? "Grain/T3_grain_tx400.jpg" : "Grain/T3_grain2.jpg"
        case "U2": file = "Grain/U2_grain2.jpg"
        case "CCD2008", "CCD12": file = "Grain/CCD2008_1.jpg"
        case "HF20": file = "HF20/hf20_grain_01.jpg"
        default: file = "Grain/k_250d_1.jpg"
        }
        lock.lock()
        defer { lock.unlock() }
        if let cached = grainTiles[file] { return cached }
        let url = Resources.root.appendingPathComponent("Textures/" + file)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let pixel = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1024,
                ] as CFDictionary)
        else { return nil }
        let tile = CIImage(cgImage: pixel).applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
        grainTiles[file] = tile
        return tile
    }

    private func blend(_ upper: CIImage, over lower: CIImage, amount: Double) -> CIImage {
        if amount <= 0 { return lower }
        if amount >= 1 { return upper.cropped(to: lower.extent) }
        return upper.applyingFilter(
            "CIDissolveTransition",
            parameters: [
                "inputTargetImage": lower, "inputTime": 1 - amount,
            ]
        ).cropped(to: lower.extent)
    }

    public func apply(_ table: ColorCube, to input: CIImage) -> CIImage {
        input.applyingFilter(
            "CIColorCubeWithColorSpace",
            parameters: [
                "inputCubeDimension": table.dimension, "inputCubeData": table.rgba, "inputColorSpace": rgb,
            ])
    }

    public func process(_ input: CIImage, recipe r: Recipe, date: Date? = nil, preview: Bool = false) throws
        -> CIImage
    {
        let frame = r.crop.area(in: input.extent)
        guard !frame.isInfinite, !frame.isEmpty else { throw CameraProblem.cannotRender }
        let base = input.cropped(to: frame).transformed(by: .init(translationX: -frame.minX, y: -frame.minY))
        let area = base.extent
        let f = r.film
        let short = min(area.width, area.height)
        var image = base
        if r.ev != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": r.ev]) }
        if r.temperature != 0 || r.tint != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500 + r.temperature * 2500, y: r.tint * 95),
                ])
        }
        let developed = image
        if r.strength > 0 {
            if let name = f.cube { image = blend(apply(try cube(name), to: image), over: image, amount: 0.58) }
            image = image.applyingFilter(
                "CIColorControls", parameters: ["inputSaturation": f.saturation, "inputContrast": f.contrast])
            let gain = 1 - f.fade
            let bias = f.fade * 0.45
            image = image.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: gain + f.warmth * 0.115, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: gain - f.warmth * 0.104, w: 0),
                    "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
                ])
            image = blend(image, over: developed, amount: r.strength)
        }
        if r.shadows != 0 || r.highlights != 0 {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputHighlightAmount": 1 + r.highlights, "inputShadowAmount": r.shadows,
                ])
        }
        if r.saturation != 1 || r.contrast != 1 {
            image = image.applyingFilter(
                "CIColorControls", parameters: ["inputSaturation": r.saturation, "inputContrast": r.contrast])
        }
        if r.mist > 0 {
            image = image.clampedToExtent().applyingFilter(
                "CIBloom",
                parameters: [
                    "inputRadius": short * 0.016, "inputIntensity": r.mist * 0.8,
                ]
            ).cropped(to: area)
        }
        if r.sharpness > 0 {
            image = image.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": r.sharpness])
        }
        if r.vignette > 0 {
            image = image.applyingFilter(
                "CIVignette", parameters: ["inputIntensity": r.vignette * 1.8, "inputRadius": 1.5])
        }
        if r.grain * r.strength > 0, let grain = tile(f) {
            let scale = max(0.25, short / 1950)
            let tiled = grain.transformed(by: .init(scaleX: scale, y: scale))
                .applyingFilter("CIAffineTile").cropped(to: area)
            let mixed = tiled.applyingFilter("CISoftLightBlendMode", parameters: ["inputBackgroundImage": image])
            image = blend(mixed, over: image, amount: min(1, f.grain * r.grain * r.strength))
        }
        if r.border {
            let d = max(1, round(short * 0.028))
            let inner = area.insetBy(dx: d, dy: d)
            if inner.width > 0 && inner.height > 0 {
                image = image.cropped(to: inner).composited(
                    over: CIImage(color: CIColor(red: 0.97, green: 0.952, blue: 0.91)).cropped(to: area))
            }
        }
        if r.dateStamp, let date, !preview { image = stamp(date, on: image, inset: r.border ? 0.057 : 0.032) }
        return image.cropped(to: area)
    }

    private func stamp(_ date: Date, on image: CIImage, inset: CGFloat) -> CIImage {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yy  MM  dd"
        let h = max(12, min(image.extent.width, image.extent.height) * 0.038)
        let size = CGSize(width: ceil(h * 7), height: ceil(h * 1.6))
        guard
            let canvas = CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        let text = NSAttributedString(
            string: fmt.string(from: date),
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                    "Menlo-Bold" as CFString, h, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                    red: 1, green: 0.48, blue: 0.18, alpha: 0.96),
            ])
        let line = CTLineCreateWithAttributedString(text)
        let pad = min(image.extent.width, image.extent.height) * inset
        canvas.textPosition = .init(x: 0, y: h * 0.35)
        CTLineDraw(line, canvas)
        guard let label = canvas.makeImage() else { return image }
        let pos = image.extent.maxX - pad - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return CIImage(cgImage: label).transformed(by: .init(translationX: pos, y: pad)).composited(over: image)
    }

    public func decode(_ data: Data, maxSide: Int? = nil) throws -> CIImage {
        if let maxSide {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                let img = CGImageSourceCreateThumbnailAtIndex(
                    src, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxSide,
                    ] as CFDictionary)
            else { throw CameraProblem.cannotDecode }
            return CIImage(cgImage: img)
        }
        guard let img = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw CameraProblem.cannotDecode
        }
        return img
    }

    public func cgImage(_ input: CIImage) throws -> CGImage {
        guard let image = context.createCGImage(input, from: input.extent, format: .RGBA8, colorSpace: rgb) else {
            throw CameraProblem.cannotRender
        }
        return image
    }

    public func jpeg(_ input: CIImage, quality: Double = 0.94) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraProblem.cannotRender
        }
        CGImageDestinationAddImage(
            dest, try cgImage(input), [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CameraProblem.cannotRender }
        return data as Data
    }

    public func diptych(_ a: CIImage, _ b: CIImage) -> CIImage {
        let w = max(1, floor(min(a.extent.width, b.extent.width)))
        let h = max(1, floor(min(min(a.extent.height, b.extent.height), w * 1.48)))
        let gap = max(2, round(w * 0.016))
        func half(_ im: CIImage, _ dx: CGFloat) -> CIImage {
            let x = floor(im.extent.midX - w / 2), y = floor(im.extent.midY - h / 2)
            return im.cropped(to: CGRect(x: x, y: y, width: w, height: h)).transformed(
                by: .init(translationX: dx - x, y: -y))
        }
        let bg = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w * 2 + gap, height: h))
        return half(a, 0).composited(over: half(b, w + gap).composited(over: bg))
    }
}
