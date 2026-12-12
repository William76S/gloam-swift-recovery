import Foundation
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

public final class FilmRenderer: @unchecked Sendable {
    public static let shared = FilmRenderer()
    public let context: CIContext
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let lock = NSLock()
    let originalLUTs: OriginalLUTLibrary
    var tables = [String: ColorCube]()
    let overrides: Set<String> = {
        let root = Resources.root.appendingPathComponent("LUTs")
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return Set(
            files.filter { ["cube", "png"].contains($0.pathExtension) }.map {
                $0.deletingPathExtension().lastPathComponent
            })
    }()
    private var grainTiles = [String: CIImage]()

    let textureCache = NSCache<NSString, CIImage>()
    public init(software: Bool = false, originalLUTDecoder: (any OriginalLUTDecoding)? = nil) {
        originalLUTs = OriginalLUTLibrary(
            root: Resources.root.appendingPathComponent("LUTs"), decoder: originalLUTDecoder)
        textureCache.totalCostLimit = 96 * 1024 * 1024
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

    func tile(_ film: Film) -> CIImage? {
        let file: String
        switch film.id.split(separator: ".").first {
        case "T3":
            if film.id == "T3.400TX" {
                file = "Grain/T3_grain_tx400.jpg"
            } else if ["T3.5205E", "T3.8552E", "T3.5219E"].contains(film.id) {
                file = "Grain/T3_grain3.jpg"
            } else {
                file = "Grain/T3_grain2.jpg"
            }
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

    func blend(_ upper: CIImage, over lower: CIImage, amount: Double) -> CIImage {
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

    public func process(
        _ input: CIImage, recipe r: Recipe, date: Date? = nil, preview: Bool = false, time: Double = 0
    ) throws
        -> CIImage
    {
        // Scope temporary filter graphs to a frame. A batch may render
        // hundreds of photos without returning to an application run loop.
        try autoreleasepool {
            if r.halfFramePair == true { return try developPair(input, style: r, date: date, preview: preview) }
            return try developFrame(input, recipe: r, date: date, preview: preview, time: time, lens: nil)
        }
    }
    func developFrame(_ input: CIImage, recipe r: Recipe, date: Date?, preview: Bool, time: Double, lens: CIImage?)
        throws -> CIImage
    {
        let frame = r.renderArea(in: input.extent)
        guard !frame.isInfinite, !frame.isEmpty else { throw CameraProblem.cannotRender }
        let base = input.cropped(to: frame).transformed(by: .init(translationX: -frame.minX, y: -frame.minY))
        let area = base.extent
        let f = r.film
        let short = min(area.width, area.height)
        var image = base
        if r.appleProRAW == true, r.rawDevelopment == true,
            ["M72", "GRD", "FX"].contains(r.camera.id) || (r.usesMeter && r.camera.id == "G1")
        {
            image = apply(try cube("01_ProRaw2BayerRaw"), to: image)
        }
        // On a negative the RAW decoder has already applied exposure and
        // neutral balance. JPEG and live inputs need their own colour pass.
        let adjustedRaw = r.usesToneResponse && r.rawDevelopment == true
        if !adjustedRaw && r.effectiveExposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": r.effectiveExposure])
        }
        if r.usesToneResponse {
            if !adjustedRaw {
                image = ToneResponse.balance(image, temperature: r.temperature * 100, tint: r.tint * 100)
            }
            image = r.baseTone.apply(to: image)
        } else if r.temperature != 0 || r.tint != 0 {
            image = image.applyingFilter(
                "CITemperatureAndTint",
                parameters: [
                    "inputNeutral": CIVector(x: 6500, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500 + r.temperature * 2500, y: r.tint * 95),
                ])
        }
        if r.usesRecoveredLight, let grade = r.diffusion, grade > 0 {
            image = (r.savedDiffusion ?? .grd).apply(to: image, amount: grade)
        }
        let developed = image
        if let stops = r.negativeExposure, stops != 0, r.strength > 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": stops])
        }
        if r.usesRecoveredLight && r.strength > 0 {
            if let effect = r.savedHalation {
                image = effect.apply(to: image)
            } else if let grade = r.halation {
                if let effect = FilmHalation.grade(grade) { image = effect.apply(to: image) }
            } else if !(r.usesMeter && r.usesU2V2), let effect = FilmHalation.stock(r.filmID) {
                image = effect.apply(to: image)
            }
            if let edge = r.savedEdgeHalation ?? (r.filmID == "G1.250D" ? EdgeHalation.g1 : nil) {
                image = edge.apply(to: image)
            }
        }
        if r.strength > 0 {
            if r.appliesDeviceCalibration, let calibration = r.calibration, calibration != .fifteen {
                image = apply(try self.calibration(calibration), to: image)
            }
            if r.usesToneResponse {
                if let layer = r.filmTone { image = layer.apply(to: image) }
            } else if r.usesSensorResponse, let development = DevelopProfile.lookup(f.id) {
                image = development.apply(image)
            }
            image = try filmLUT(image, recipe: r)
            if r.usesToneResponse, let shoulder = r.savedShoulder ?? r.builtInShoulder {
                image = shoulder.apply(to: image)
            }
            image = blend(image, over: developed, amount: r.strength)
        }
        if !r.usesToneResponse && (r.shadows > 0 || r.highlights < 0) {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputHighlightAmount": 1 + min(0, r.highlights), "inputShadowAmount": max(0, r.shadows),
                ])
        }
        // The system filter only recovers highlights and lifts shadows. Apply the
        // opposite adjustments as masked exposure changes in linear light.
        if !r.usesToneResponse && (r.highlights > 0 || r.shadows < 0) {
            let mask = image.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.52])
            let light = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": max(0, r.highlights)])
            let dark = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": min(0, r.shadows) * 2])
            image = light.applyingFilter(
                "CIBlendWithMask", parameters: ["inputMaskImage": mask, "inputBackgroundImage": dark])
        }
        let finalContrast = r.usesToneResponse ? 1 : r.contrast
        if r.saturation != 1 || finalContrast != 1 {
            image = image.applyingFilter(
                "CIColorControls", parameters: ["inputSaturation": r.saturation, "inputContrast": finalContrast])
        }
        if r.mist > 0, r.opticalModel != nil {
            image = blackMist(image, strength: r.mist, quality: r.mistQuality ?? (preview ? .preview : .balanced))
        } else if r.mist > 0 {
            image = image.clampedToExtent().applyingFilter(
                "CIBloom",
                parameters: [
                    "inputRadius": short * 0.016, "inputIntensity": r.mist * 0.8,
                ]
            ).cropped(to: area)
        }
        let sharpenLast = r.optics?.sharpen?.beforeTexture == false
        if !sharpenLast { image = sharpen(image, recipe: r) }
        if !r.usesToneResponse, let vibrance = r.vibrance, vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance])
        }
        let white = r.whitePoint ?? 1, black = r.blackPoint ?? 0
        if white != 1 || black != 0 {
            let slope = 1 / max(0.1, white - black)
            let v = CIVector(x: -black * slope, y: slope, z: 0, w: 0)
            image = image.applyingFilter(
                "CIColorPolynomial",
                parameters: ["inputRedCoefficients": v, "inputGreenCoefficients": v, "inputBlueCoefficients": v])
        }
        if r.strength > 0 || (r.halation ?? 0) > 0 || (r.diffusion ?? 0) > 0 || r.vignette > 0 || r.blueShift != nil
            || r.redShift != nil
        {
            image = try optics(image, style: r, lens: lens)
            image = grained(image, style: r, time: time)
        }
        if sharpenLast { image = sharpen(image, recipe: r) }
        if (r.leak ?? 0) > 0 || (r.dust ?? 0) > 0 {
            image = printWear(image, recipe: r, seed: date?.timeIntervalSince1970 ?? 0)
        }
        if !preview {
            if r.dateStamp, let date { image = imprint(date, style: r, on: image) }
            if r.border { image = mount(image, style: r, date: date) }
        }
        return image.cropped(to: area)
    }

    public func developSource(
        _ url: URL, maxSide: Int? = nil, flash: FlashBalance? = nil, geometry: NegativeGeometry? = nil,
        recipe: Recipe? = nil
    ) throws -> CIImage {
        if url.pathExtension.lowercased() == "dng" {
            return try rawSource(
                CIRAWFilter(imageURL: url), maxSide: maxSide, flash: flash, geometry: geometry,
                development: recipe?.negativeSettings)
        }
        return try decode(Data(contentsOf: url, options: .mappedIfSafe), maxSide: maxSide)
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
        try autoreleasepool {
            guard let image = context.createCGImage(input, from: input.extent, format: .RGBA8, colorSpace: rgb)
            else {
                throw CameraProblem.cannotRender
            }
            return image
        }
    }

    public func jpeg(_ input: CIImage, quality: Double = 0.94, properties: [CFString: Any] = [:]) throws -> Data {
        try autoreleasepool {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else {
                throw CameraProblem.cannotRender
            }
            var options = properties
            options[kCGImageDestinationLossyCompressionQuality] = quality
            CGImageDestinationAddImage(dest, try cgImage(input), options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw CameraProblem.cannotRender }
            return data as Data
        }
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
