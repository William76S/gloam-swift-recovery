import CoreImage
import Foundation

/// Tone and colour parameters reconstructed from the film descriptions.
/// Names and artwork are recovered; these response curves are estimates.
private struct StockCurve {
    let toe, mid, shoulder, coolShadows, amberLights, foliage, sky, skin: Float
    init(_ values: (Float, Float, Float, Float, Float, Float, Float, Float)) {
        (toe, mid, shoulder, coolShadows, amberLights, foliage, sky, skin) = values
    }
    static func curve(_ id: String) -> StockCurve {
        // Offsets are per cent of normalized sRGB. Chroma terms are selective.
        let p: (Float, Float, Float, Float, Float, Float, Float, Float)
        switch id {
        case "T3.5207E": p = (1, 2.5, -2.4, 1.4, 2.2, -1, 0.8, 1.6)
        case "T3.5219E": p = (-2, -0.5, -2.6, 4.8, 2.7, -2, 4, 1.1)
        case "T3.EK100L": p = (-1, 1, -1.3, 2.0, 1, -3, 3.5, 2.2)
        case "T3.5205E": p = (2.2, 1, -4, 3, 4, -4.5, -2, 1)
        case "T3.8552E": p = (-1, -1, -5, 2.6, 3.8, -4, -1, 1.8)
        case "T3.400TX": p = (-2, 1.5, -1, 0, 0, 0, 0, 0)
        case "T3.U400L": p = (1.2, 2.2, -2, 2.4, 1.2, 2.5, 3.7, 1.6)
        case "T3.PR400L": p = (1, 1.9, -2.5, 1.4, 1.8, -3, 0.8, 4.7)
        case "U2.C100": p = (1.7, 2.6, -2, 1, 1.2, -0.5, 2, 1.6)
        case "U2.G200": p = (-0.5, 1, -2, 1, 4.7, -4.3, 1.1, 2.3)
        case "U2.U400": p = (0, 1.3, -2.4, 1.6, 1, 0.8, 3.2, 2)
        case "U2.XT400": p = (0.7, 0.5, -3, 0, 0, 0, 0, 0)
        case "U2.CP200": p = (1.1, 1.3, -3, 2.4, 4, -4, 1.6, 1.8)
        case "GRD.STD": p = (0, 0, 0, 0, 0, 0, 0, 0)
        case "GRD.NEG": p = (1.8, 1.4, -2.1, 1.2, 1, -1.1, 1, 2.1)
        case "GRD.POS": p = (-1, -0.2, -1.3, 1, -0.5, 1, 5, 3)
        case "GRD.POSR2": p = (-1.2, 0.6, -1.1, 2, -0.4, 0.5, 6, 1.5)
        case "GRD.MONO": p = (0.6, 1.6, -2, 0, 0, 0, 0, 0)
        case "GRD.HIBW": p = (-5, -2.3, 1, 0, 0, 0, 0, 0)
        case "FX.NC": p = (0.8, 0.5, -2.8, 3, 1.6, -3.1, -1.9, 1.5)
        case "FX.NCR": p = (-1, 0, -2, 3.4, 2.6, -5, -2, 2.1)
        case "FX.NN": p = (0.7, 1.5, -3.8, 1.6, 5.7, -2.8, -1.5, 2)
        case "FX.CC": p = (-2.2, -0.5, -2.4, 4.3, 0.5, -2.5, -2.4, 0.8)
        case "CCD2008.R51": p = (-1.1, 0.8, -1, 2, 0.1, -1, 1, 1.5)
        case "CCD2008.IP5": p = (-0.8, 1.7, -1.9, 0.6, 3.2, 0.5, 0.3, 2.2)
        case "CCD2008.Z110": p = (1.2, 1.6, -2.6, 0.6, 3.6, -1.9, 0.2, 1)
        case "CCD12.STD": p = (-0.5, 0, -0.8, 2.5, 0, 1.9, 2, 0.7)
        case "CCD12.SKIN": p = (1, 3.2, -2.6, 0.4, 1, -2, 0, 1.7)
        case "CCD12.BLUE": p = (-1.5, -0.5, -1.2, 3, 0, 1.8, 5.5, 1.8)
        case "GHALF.50D": p = (1.5, 2.1, -3, 1.3, 3.1, -1.5, 0.2, 0.8)
        case "GHALF.250D": p = (0.8, 0.6, -2.8, 1.2, 2.3, -1.1, 1.1, 1.2)
        case "GHALF.500T": p = (-0.8, -0.7, -2.5, 5.5, 1, -1.4, 3.8, 0.6)
        case "M72.250D": p = (0.3, 1, -2, 1.5, 1.4, -0.5, 1.2, 1.3)
        case "G1.250D": p = (0.4, 0.8, -1, 0.8, 1.2, 0.2, 0.9, 0.8)
        case "HF20.STD": p = (-0.4, 1, 0, 0, 0, 0, 1.2, 0)
        case "HF20.CINEMA": p = (0.4, 1.5, -3.1, 3.7, 3.8, -3, 1.4, 1.3)
        case "HF20.CINEMA2": p = (1.6, 1.8, -3.8, 2.3, 0.6, -1.5, 1.1, 1)
        default: p = (0, 0, 0, 0, 0, 0, 0, 0)
        }
        return StockCurve(p)
    }
    private func limiter(_ value: Float) -> Float { max(0, min(1, value)) }
    func map(_ color: SIMD3<Float>, film: Film) -> SIMD3<Float> {
        let r = color.x, g = color.y, b = color.z
        let gray = r * 0.243 + g * 0.675 + b * 0.082
        let low = (1 - gray) * (1 - gray)
        let high = gray * gray
        let middle = 4 * gray * (1 - gray)
        let y = (gray - 0.45) * Float(film.contrast) + 0.45 + (toe * low + mid * middle + shoulder * high) * 0.01
        let sat = Float(film.saturation) * (1 - 0.18 * high)
        var output = SIMD3<Float>(repeating: y) + (color - SIMD3(repeating: gray)) * sat
        if film.saturation > 0 {
            let cool = 0.01 * coolShadows * low, heat = 0.01 * amberLights * high
            output += SIMD3(-cool, 0.20 * cool, cool) + SIMD3(heat, heat * 0.38, -heat)
            let warm = Float(film.warmth) * 0.062 * gray
            output += SIMD3(warm, 0, -warm)
            let leaves = limiter((g - max(r, b)) * 3) * foliage * 0.01
            let blue = limiter((b - max(r, g)) * 3) * sky * 0.01
            let face = limiter((r - b) * 4) * limiter(1.1 - abs((r + b) * 0.5 - g) * 5) * middle * skin * 0.01
            output += SIMD3(face - leaves * 0.6 - blue * 0.6, leaves + face * 0.25, blue + leaves * 0.4)
        }
        output = output * (1 - Float(film.fade)) + SIMD3(repeating: Float(film.fade) * 0.5)
        return SIMD3(limiter(output.x), limiter(output.y), limiter(output.z))
    }
}

extension ColorCube {
    init(stock: Film) {
        let curve = StockCurve.curve(stock.id)
        let d = 25
        var samples = [SIMD4<Float>]()
        samples.reserveCapacity(d * d * d)
        for b in 0..<d {
            for g in 0..<d {
                for r in 0..<d {
                    let rgb = SIMD3<Float>(Float(r), Float(g), Float(b)) / Float(d - 1)
                    samples.append(SIMD4(curve.map(rgb, film: stock), 1))
                }
            }
        }
        self.init(dimension: d, rgba: samples.withUnsafeBytes { Data($0) })
    }
}

extension FilmRenderer {
    func stockTable(_ film: Film) throws -> ColorCube {
        let id = "profile:" + film.id
        lock.lock()
        if let table = tables[id] { lock.unlock(); return table }
        lock.unlock()
        // An exported standard LUT with a matching identifier supersedes the estimated response.
        let root = Resources.root.appendingPathComponent("LUTs")
        let url = root.appendingPathComponent(film.id + ".cube")
        let hald = root.appendingPathComponent(film.id + ".png")
        let table: ColorCube
        if FileManager.default.fileExists(atPath: url.path) {
            table = try ColorCube(file: url)
        } else if FileManager.default.fileExists(atPath: hald.path), let image = CIImage(contentsOf: hald) {
            table = try ColorCube(hald: cgImage(image))
        } else {
            table = ColorCube(stock: film)
        }
        lock.lock(); tables[id] = table; lock.unlock()
        return table
    }

    func filmTexture(_ path: String) -> CIImage? {
        if let image = textureCache.object(forKey: path as NSString) { return image }
        let url = Resources.root.appendingPathComponent("Textures/" + path)
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        // The horizontal G-HALF scan occupies only the top edge of its
        // 8000 × 2814 transparent canvas. Release the unused region.
        if path.hasSuffix("A_V_24_1.png") {
            let edge = CGRect(x: 0, y: image.extent.maxY - 80, width: image.extent.width, height: 80)
            if let bitmap = context.createCGImage(image, from: edge) {
                let strip = CIImage(cgImage: bitmap)
                textureCache.setObject(strip, forKey: path as NSString, cost: bitmap.bytesPerRow * bitmap.height)
                return strip
            }
        }
        textureCache.setObject(
            image, forKey: path as NSString, cost: Int(image.extent.width * image.extent.height) * 4)
        return image
    }
    func stretch(_ image: CIImage, to rect: CGRect) -> CIImage {
        let origin = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
        return origin.transformed(
            by: .init(scaleX: rect.width / image.extent.width, y: rect.height / image.extent.height)
        )
        .transformed(by: .init(translationX: rect.minX, y: rect.minY)).cropped(to: rect)
    }

    func optics(_ source: CIImage, style: Recipe, lens: CIImage?) throws -> CIImage {
        var image = source
        let area = image.extent
        let side = min(area.width, area.height)
        let tag = style.camera.id
        if !style.usesRecoveredLight && ((style.halation ?? 0) > 0 || (style.diffusion ?? 0) > 0) {
            let halo = style.halation ?? 0
            let glow = style.diffusion ?? 0
            let luma = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
            let key = source.applyingFilter(
                "CIColorMatrix", parameters: ["inputRVector": luma, "inputGVector": luma, "inputBVector": luma]
            )
            .applyingFilter(
                "CIColorPolynomial",
                parameters: [
                    "inputRedCoefficients": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputGreenCoefficients": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBlueCoefficients": CIVector(x: 0, y: 0, z: 0, w: 1),
                ])
            func blur(_ radius: CGFloat, _ tint: CIColor) -> CIImage {
                let highlight = key.applyingFilter(
                    "CIFalseColor", parameters: ["inputColor0": CIColor.black, "inputColor1": tint])
                return highlight.clampedToExtent().applyingFilter(
                    "CIGaussianBlur", parameters: ["inputRadius": max(1, radius)]
                ).cropped(to: area)
            }
            if halo > 0 {
                let red = blur(side * 0.009, CIColor(red: 1, green: 0.25, blue: 0.09))
                let ring = red.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": image])
                image = blend(ring, over: image, amount: 0.55 * sqrt(halo))
            }
            if glow > 0 {
                let veil = blur(side * 0.018, .white).applyingFilter(
                    "CIScreenBlendMode", parameters: ["inputBackgroundImage": image])
                image = blend(veil, over: image, amount: min(0.8, 0.32 * sqrt(glow)))
            }
        }
        let retro = tag == "HF20" && style.retroVideo == true
        if style.usesSensorResponse, style.strength > 0, let response = SensorResponse.profile(style.filmID) {
            image = response.render(image, style: style, renderer: self)
        } else if style.strength > 0 && (retro || style.filmID == "CCD2008.R51") {
            let reduction = retro ? min(1, 540 / side) : min(1, 1760 / side)
            if reduction < 1 {
                let reduced = image.applyingFilter(
                    "CILanczosScaleTransform", parameters: ["inputScale": reduction, "inputAspectRatio": 1])
                image = stretch(reduced, to: area)
            }
            let offset = side * (retro ? 0.0017 : 0.00085)
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            let red = image.clampedToExtent().transformed(by: .init(translationX: offset, y: 0))
                .applyingFilter("CIColorMatrix", parameters: ["inputGVector": zero, "inputBVector": zero])
            let cyan = image.applyingFilter("CIColorMatrix", parameters: ["inputRVector": zero])
            let fringe = red.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": cyan])
                .cropped(to: area)
            image = blend(fringe, over: image, amount: retro ? 0.66 : 0.35)
        }
        image = try edgeColor(image, style: style, lens: lens)
        if style.redShift != nil || style.blueShift != nil {
            let red = CGFloat(style.redShift ?? 0) * 0.022, blue = CGFloat(style.blueShift ?? 0) * 0.022
            image = image.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: 1 + red, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1 + blue, w: 0),
                ])
        }
        return image.cropped(to: area)
    }

    func grained(_ image: CIImage, style: Recipe, time: Double) -> CIImage {
        let id = style.film.id
        let camera = style.camera.id
        if (camera == "CCD2008" && style.useCCDNoise == false) || (camera == "HF20" && style.retroVideo == false) {
            return image
        }
        let amount = style.grain * style.strength * style.film.grain
        guard amount > 0 else { return image }
        let bounds = image.extent
        let factor = max(0.25, min(bounds.width, bounds.height) / 1920)
        var base = image
        let animated = camera == "HF20" && style.retroVideo == true
        let variant = 1 + (Int(abs(time.isFinite ? time : 0) * 25) % 6)
        let optics = style.optics
        let baseAmount =
            optics?.usesBaseGrain == false
            ? (optics?.shadow == nil ? max(0, style.grain - 1) * style.strength * style.film.grain : 0)
            : amount
        let grain: CIImage?
        if animated {
            grain = filmTexture("HF20/hf20_grain_0\(variant).jpg")
        } else if let profile = optics?.grain {
            grain = filmTexture("Grain/" + profile.texture + ".jpg")
        } else if baseAmount == 0 && style.shadowGrain == nil {
            grain = nil
        } else {
            grain = tile(style.film)
        }
        func overlay(
            _ source: CIImage, _ texture: CIImage, _ strength: Double, screen: Bool = false, scale: Double = 1,
            weight: CIImage? = nil
        ) -> CIImage {
            let tiled = texture.transformed(by: .init(scaleX: factor * scale, y: factor * scale)).applyingFilter(
                "CIAffineTile"
            )
            .cropped(to: bounds)
            if let weight { return grainScan(source, texture: tiled, strength: strength, weight: weight) }
            // The supplied scans are display-referred. Soft light needs its
            // middle gray at 0.5. Dark scans are additive screen layers.
            let light = tiled.applyingFilter("CILinearToSRGBToneCurve")
            let mixed = light.applyingFilter(
                screen ? "CIScreenBlendMode" : "CISoftLightBlendMode",
                parameters: ["inputBackgroundImage": source])
            return blend(mixed, over: source, amount: min(1, max(0, strength)))
        }
        if let grain, baseAmount > 0 {
            let tile =
                style.film.saturation == 0 && optics != nil
                ? grain.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0]) : grain
            let weight = style.usesSensorResponse ? Self.grainWeight(film: id) : nil
            let gain = optics?.grain?.gain ?? 1
            let intensity = weight == nil ? baseAmount * gain : style.grain * style.strength * gain
            base = overlay(base, tile, intensity, scale: optics?.grain?.scale ?? 1, weight: weight)
        }
        if id == "U2.C100" || id == "U2.CP200" || id == "T3.U400L" {
            let name = id == "U2.C100" ? "U2ScreenGrain1" : "U2_sgrain"
            if let scan = filmTexture("ScreenGrain/" + name + ".jpg") {
                base = overlay(base, scan, amount * 0.25, screen: true)
            }
        }
        let names = [
            "T3.5207E": "T3_ShaowGrain_5207", "T3.5205E": "ShaowGrain5205", "T3.400TX": "ShaowGrainTX400",
            "T3.EK100L": "T3_ShaowGrain_EK100", "T3.8552E": "T3_ShaowGrain_8552",
            "T3.5219E": "ShaowGrain2", "T3.PR400L": "ShaowGrain2", "CCD2008.R51": "CCD2008_ShadowGrain_STD",
        ]
        let shadowName = optics == nil ? names[id] : optics?.shadow?.texture
        let shadow = shadowName.flatMap { filmTexture("ShadowGrain/" + $0 + ".jpg") }
        if let scan = shadow ?? (style.shadowGrain == nil ? nil : grain) {
            let mask = base.applyingFilter(
                "CIColorControls", parameters: ["inputSaturation": 0, "inputContrast": 1.6]
            ).applyingFilter("CIColorInvert").applyingFilter("CIColorClamp")
            var pattern = scan
            if style.film.saturation == 0 {
                pattern = scan.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0])
            }
            let dense = overlay(
                base, pattern, amount * (style.shadowGrain ?? 0.7) * (shadow == nil ? 1 : 0.36),
                screen: shadow != nil, scale: optics?.shadow?.scale ?? 1)
            base = dense.applyingFilter(
                "CIBlendWithMask", parameters: ["inputMaskImage": mask, "inputBackgroundImage": base])
        }
        return base.cropped(to: bounds)
    }
}
