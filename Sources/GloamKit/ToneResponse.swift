import CoreImage
import Foundation

/// A film can supply its own response to bright pixels. The shoulder is
/// separate from the user's Highlights dial and from the optical bloom.
struct HighlightShoulder: Codable, Equatable, Sendable {
    let threshold, rolloff, compression, desaturation, whiteBlend, opacity, skipThreshold: Double

    static let ccd = Self(
        threshold: 0.89, rolloff: 0.08, compression: 0.5, desaturation: 0.5,
        whiteBlend: 0.2, opacity: 1, skipThreshold: 0.001)
    static let off = Self(
        threshold: 0, rolloff: 0, compression: 0, desaturation: 0, whiteBlend: 0, opacity: 0, skipThreshold: 0)

    private struct Response {
        let scale: CIImage
        let bias: CIImage
        init(_ config: HighlightShoulder) {
            // For fixed luminance, desaturation, compression and the white
            // blend form a single affine transform of each colour channel.
            func coefficients(_ y: Double) -> (Double, Double) {
                let t = min(0.999, max(0, config.threshold))
                let width = min(1 - t, max(0.0001, config.rolloff))
                let mask = ToneResponse.smooth((y - t) / width)
                let blend = mask * config.compression
                let phase = min(1, max(0, (y - t) / (1 - t)))
                let compressed = 1 - (1 - t) * pow(1 - phase, 1 + 5 * config.compression)
                let target = y + (compressed - y) * blend
                let light = 1 + (target / max(0.0001, y) - 1) * mask
                let gray = mask * config.desaturation
                let white = mask * config.whiteBlend
                return (light * (1 - gray) * (1 - white), y * gray * light * (1 - white) + white)
            }
            scale = FilmSignal.curve { coefficients($0).0 }
            bias = FilmSignal.curve { coefficients($0).1 }
        }
    }
    private static let ccdResponse = Response(ccd)
    func apply(to image: CIImage) -> CIImage {
        guard opacity > skipThreshold, max(compression, desaturation, whiteBlend) > skipThreshold else {
            return image
        }
        let response = self == .ccd ? Self.ccdResponse : Response(self)
        let positive = FilmSignal.positive(image)
        let light = FilmSignal.luma(positive)
        let factor = light.applyingFilter("CIColorMap", parameters: ["inputGradientImage": response.scale])
        let bias = light.applyingFilter("CIColorMap", parameters: ["inputGradientImage": response.bias])
        let mapped = FilmSignal.add(FilmSignal.multiply(positive, factor), bias).applyingFilter("CIColorClamp")
        guard opacity < 1 else { return mapped }
        return FilmSignal.add(FilmSignal.scale(image, 1 - opacity), FilmSignal.scale(mapped, opacity))
    }
}

extension HighlightShoulder {
    init?(archive: ArchiveEffects.Row) {
        let fields = ["threshold", "rolloff", "compression", "desaturation", "whiteBlend", "opacity"]
        let v = fields.compactMap { ArchiveEffects.number(archive[$0]) }
        guard v.count == 6, v.allSatisfy({ (0...1).contains($0) }) else { return nil }
        let skip = ArchiveEffects.number(archive["skipThreshold"]) ?? 0.001
        guard (0...1).contains(skip) else { return nil }
        self.init(
            threshold: v[0], rolloff: v[1], compression: v[2], desaturation: v[3], whiteBlend: v[4], opacity: v[5],
            skipThreshold: skip)
    }
}

/// Linear-space tone adjustments. The model stores editing values separately
/// from the profile defaults, including when the two stages share a filter.
enum ToneResponse {
    static func smooth(_ input: Double) -> Double {
        let x = min(1, max(0, input))
        return x * x * (3 - 2 * x)
    }

    static func contrast(_ image: CIImage, amount: Double) -> CIImage {
        guard abs(amount) >= 0.0001 else { return image }
        let x = min(1, max(-1, amount / 100))
        let ev = x * (x < 0 ? 2 : 1.5)
        return image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": ev])
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 + 0.5 * x])
    }

    static func balance(_ image: CIImage, temperature: Double, tint: Double) -> CIImage {
        guard abs(temperature) >= 0.0001 || abs(tint) >= 0.0001 else { return image }
        return image.applyingFilter(
            "CITemperatureAndTint",
            parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - 30 * temperature, y: tint),
            ])
    }

    /// Fill the remaining five-point filter slots by linear interpolation at
    /// quarter stops, keeping the original, possibly nonuniform, nodes.
    static func curve(_ image: CIImage, _ points: [CGPoint], extrapolate: Bool = true) -> CIImage {
        var line = points
        guard line.count >= 2, line.count <= 5 else { return image }
        if line.first?.x != 0 { line.insert(.zero, at: 0) }
        if line.last?.x != 1 { line.append(CGPoint(x: 1, y: 1)) }
        guard line.count <= 5 else { return image }
        for x in [0.25, 0.50, 0.75] where line.count < 5 {
            guard !line.contains(where: { abs($0.x - x) < 1e-6 }),
                let upper = line.firstIndex(where: { $0.x > x }), upper > 0
            else { continue }
            let a = line[upper - 1], b = line[upper]
            let y = a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            line.insert(CGPoint(x: x, y: y), at: upper)
        }
        guard line.count == 5, let filter = CIFilter(name: "CIToneCurve") else { return image }
        if filter.inputKeys.contains("inputExtrapolate") {
            filter.setValue(extrapolate, forKey: "inputExtrapolate")
        }
        for (i, point) in line.enumerated() {
            filter.setValue(CIVector(cgPoint: point), forKey: "inputPoint" + String(i))
        }
        filter.setValue(image.applyingFilter("CILinearToSRGBToneCurve"), forKey: kCIInputImageKey)
        guard let mapped = filter.outputImage else { return image }
        return mapped.applyingFilter("CISRGBToneCurveToLinear").cropped(to: image.extent)
    }

    static func shadow(_ image: CIImage, amount: Double) -> CIImage {
        guard abs(amount) >= 0.001 else { return image }
        let range = min(1, max(-1, amount)) * 0.3
        let toe = CGPoint(x: max(0, -range), y: max(0, range))
        return curve(image, [toe, CGPoint(x: 0.75, y: 0.75), CGPoint(x: 1, y: 1)])
    }

    static func black(_ image: CIImage, amount: Double) -> CIImage {
        guard abs(amount) >= 0.001 else { return image }
        return curve(
            image,
            [.zero, CGPoint(x: 0.25, y: 0.25 + 0.15 * amount), CGPoint(x: 0.75, y: 0.75), CGPoint(x: 1, y: 1)])
    }

    /// The highlight operation changes peak intensity, keeping the RGB ratio.
    /// Include super-white values during RAW recovery.
    static func highlights(_ image: CIImage, amount: Double, compensation: Double, lowLinear: Bool) -> CIImage {
        let a = min(1, max(-1, amount))
        guard abs(a) >= 0.001 else { return image }
        // The map t = peak / (peak + 0.2) gives thresholds 0.05 and
        // 0.10 exact entries at 1/5 and 1/3 in the 4096-sample ramp.
        // Its upper tail still covers unbounded positive RAW highlights.
        let gain = FilmSignal.curve { x in
            if x == 1 { return a > 0 ? 0 : 1 - 2 * a }
            let peak = 0.2 * x / (1 - x)
            func recover(_ threshold: Double, _ strength: Double) -> Double {
                guard peak > threshold else { return peak }
                let t = peak - threshold
                return threshold + (strength > 0 ? t / (1 + strength * t) : t * (1 - strength))
            }
            if lowLinear {
                guard peak > 0.05 else { return 1 }
                let original = recover(0.1, 2 * a)
                let lift = recover(0.05, (a > 0 ? 4 : 2) * a)
                let blend = (1 - smooth((peak - 0.14) / 0.16)) * (a < 0 ? 0.25 : 1)
                return (original + (lift - original) * blend) / peak
            }
            guard peak > 0.1 else { return 1 }
            let local = (1 - smooth((peak - 0.14) / 0.14)) * (a < 0 ? 0.5 : 8)
            return recover(0.1, 2 * a * (1 + local * compensation)) / peak
        }
        let peak = FilmSignal.positive(image.applyingFilter("CIMaximumComponent"))
        let coordinate = FilmSignal.scale(peak, 1, bias: 0.2).applyingFilter(
            "CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: peak])
        let multiplier = coordinate.applyingFilter(
            "CIColorMap", parameters: ["inputGradientImage": gain])
        return FilmSignal.multiply(image, multiplier).cropped(to: image.extent)
    }
}

extension Recipe {
    var usesToneResponse: Bool {
        opticalModel == .pipeline
            && (processingRevision == 4 || processingRevision == 5 || processingRevision == 6 || usesLUTProfiles)
            && !filmID.hasPrefix("HF20.")
    }
    var contrastDial: Double { (contrast - 1) / (contrast < 1 ? 0.45 : 0.6) }
    var shadowDial: Double { shadows / (shadows < 0 ? 0.6 : 0.9) }
    var builtInShoulder: HighlightShoulder? { filmID.hasPrefix("CCD2008.") ? .ccd : nil }
}

/// Parameters that may be embedded independently in the base and film
/// development layers of a camera archive.
struct ToneLayer: Codable, Equatable, Sendable {
    var warmth = 0.0, tint = 0.0, brightness = 0.0, contrast = 0.0
    var shadow = 0.0, systemShadow = 0.0, highlight = 1.0, recovery = 0.0, compensation = 0.0
    var black = 0.0, white = 0.0, vibrance = 0.0
    var lowLinear = false
    var points: [CGPoint] = []
    var extrapolate = true

    init() {}
    init(archive: ArchiveEffects.Row) {
        func read(_ key: String, _ range: ClosedRange<Double> = -1...1, default fallback: Double = 0) -> Double {
            guard let n = ArchiveEffects.number(archive[key]), range.contains(n) else { return fallback }
            return n
        }
        warmth = read("temperatureAmount", -100...100)
        tint = read("tintAmount", -100...100)
        brightness = read("brightnessAmount", -5...5)
        contrast = read("contrastAmount", -100...100)
        shadow = read("shadowAmount")
        systemShadow = read("systemShadowAmount")
        highlight = read("highlightAmount", 0...1, default: 1)
        recovery = read("naturalHighlightAmount")
        compensation = read("naturalHighlightCompensation", 0...1)
        lowLinear =
            (archive["naturalHighlightResponse"] as? String)?.lowercased().contains("lowlinear") == true
            || ArchiveEffects.number(archive["naturalHighlightResponse"]) == 2
        black = read("blackAmount")
        white = read("whiteAmount")
        vibrance = read("vibranceAmount", -100...100)
        if ArchiveEffects.flag(archive["isLinearToneCurveEnabled"]) != false,
            let curve = archive["linearToneCurve"] as? ArchiveEffects.Row,
            let rows = curve["controlPoints"] as? [Any], (2...5).contains(rows.count)
        {
            let coordinates = rows.compactMap { row -> CGPoint? in
                let keyed = row as? ArchiveEffects.Row
                let pair = row as? [Any]
                guard let x = ArchiveEffects.number(keyed?["x"] ?? pair?.first),
                    let y = ArchiveEffects.number(keyed?["y"] ?? (pair?.count == 2 ? pair?.last : nil)),
                    (0...1).contains(x), (0...1).contains(y)
                else { return nil }
                return CGPoint(x: x, y: y)
            }
            if coordinates.count == rows.count,
                zip(coordinates, coordinates.dropFirst()).allSatisfy({ $0.x < $1.x })
            {
                points = coordinates
                extrapolate = ArchiveEffects.flag(curve["extrapolate"]) ?? true
            }
        }
    }

    func apply(to source: CIImage) -> CIImage {
        var image = ToneResponse.balance(source, temperature: warmth, tint: tint)
        if brightness != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": brightness]) }
        if points.contains(where: { abs($0.x - $0.y) >= 1e-6 }) {
            image = ToneResponse.curve(image, points, extrapolate: extrapolate)
        }
        image = ToneResponse.contrast(image, amount: contrast)
        if highlight != 1 {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust", parameters: ["inputHighlightAmount": highlight, "inputShadowAmount": 0])
        }
        image = ToneResponse.shadow(image, amount: shadow)
        image = ToneResponse.black(image, amount: black)
        if white > 0 {
            image = ToneResponse.curve(image, [.zero, CGPoint(x: 1 - white * 0.2, y: 1)])
        } else if white < 0 {
            image = ToneResponse.curve(
                image, [.zero, CGPoint(x: 0.68, y: 0.68), CGPoint(x: 1, y: 1 + white * 0.3)])
            let magnitude = -1.5 * white
            image = ToneResponse.curve(
                image,
                [
                    .zero, CGPoint(x: 0.45, y: 0.45 - 0.005 * magnitude),
                    CGPoint(x: 0.7, y: 0.7 - 0.035 * magnitude), CGPoint(x: 0.88, y: 0.88 - 0.075 * magnitude),
                    CGPoint(x: 1, y: 1 - 0.065 * magnitude),
                ])
        }
        if systemShadow != 0 {
            image = image.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: ["inputHighlightAmount": 1, "inputShadowAmount": systemShadow])
        }
        image = ToneResponse.highlights(image, amount: recovery, compensation: compensation, lowLinear: lowLinear)
        if vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance / 100])
        }
        return image.cropped(to: source.extent)
    }
}

extension Recipe {
    var baseTone: ToneLayer {
        var result = savedBaseTone ?? ToneLayer()
        result.contrast = contrastDial * 100
        result.shadow = shadowDial
        result.recovery = -highlights / 0.9
        result.vibrance = (vibrance ?? 0) * 100
        return result
    }
    var filmTone: ToneLayer? {
        if let savedFilmTone { return savedFilmTone }
        if let variantTone = variant?.tone { return variantTone }
        guard let stock = DevelopProfile.lookup(filmID) else { return nil }
        var result = ToneLayer()
        result.warmth = stock.warmth
        result.tint = stock.tint
        result.shadow = stock.shadow
        result.black = stock.black
        result.vibrance = stock.vibrance
        return result
    }
}
