import CoreImage
import Foundation

/// Three color channels, each with near, middle and far scattering bands.
/// The spatial reference is the long side of the full picture.
struct HighlightDiffusion: Codable, Equatable, Sendable {
    let referenceLongEdge: Double
    let radiusScale: Double
    let radii: [SIMD3<Double>]
    let scattering: [SIMD3<Double>]

    static let grd = Self(
        referenceLongEdge: 1505, radiusScale: 1,
        radii: [
            SIMD3(3.805808208417221, 9.814061214365715, 57.35978703753687),
            SIMD3(3.021759986618467, 9.35685576655474, 83.19762038032049),
            SIMD3(2.7478641818592724, 9.159060205719838, 81.83654707923257),
        ],
        scattering: [
            SIMD3(0.08099332966760885, 0.07748954614291617, 0.0021699251123762993),
            SIMD3(0.05983225941370374, 0.09832633792179718, 0.0024212223335213718),
            SIMD3(0.035795090959009075, 0.10157823074591324, 0.005250926846953074),
        ])

    func apply(to input: CIImage, amount: Double) -> CIImage {
        guard amount.isFinite, amount > 0, radii.count == 3, scattering.count == 3,
            referenceLongEdge > 0, radiusScale > 0
        else { return input }
        let pixels = max(input.extent.width, input.extent.height) * radiusScale / referenceLongEdge
        // Normalize the direct exposure separately for every channel. A
        // uniform field must retain its luminance and white balance.
        let strength = min(2, amount)
        let direct = scattering.map { max(0, 1 - strength * $0.sum()) }
        var output = FilmSignal.rgb(input, direct[0], direct[1], direct[2])
        for band in 0..<3 {
            for channel in 0..<3 {
                let weight = scattering[channel][band] * strength
                guard weight > 0 else { continue }
                let blurred = FilmSignal.scatter(input, radius: radii[channel][band] * pixels)
                var multiplier = SIMD3<Double>(repeating: 0)
                multiplier[channel] = weight
                let layer = FilmSignal.rgb(blurred, multiplier.x, multiplier.y, multiplier.z)
                output = FilmSignal.add(output, layer)
            }
        }
        return output.cropped(to: input.extent)
    }
}

/// A stock's reflected-light exposure and incremental losses are in stops.
/// Green loses light from red, then blue loses light from green. Distances
/// are cumulative, in pixels at a reference width of 1000.
struct FilmHalation: Codable, Equatable, Sendable {
    typealias Triplet = SIMD3<Double>
    enum Correction: Int, Codable, Sendable { case none, white, color }
    let stops, blur, sensitivity: Triplet
    let exponential: Bool
    let correction: Correction
    init(
        _ stops: Triplet, _ blur: Triplet, _ sensitivity: Triplet, exponential: Bool = true,
        correction: Correction = .color
    ) {
        self.stops = stops; self.blur = blur; self.sensitivity = sensitivity
        self.exponential = exponential; self.correction = correction
    }
    static func grade(_ amount: Double) -> Self? {
        guard amount.isFinite, amount > 0 else { return nil }
        let scale: [(Double, Double)] = [(0.125, -4.1), (0.25, -3.35), (0.5, -2.5), (1, -1.58)]
        var loss = scale[0].1
        // Match discrete markings exactly, interpolate manual edits in EV.
        if amount < scale[0].0 {
            loss += log2(amount / scale[0].0)
        } else {
            for (lo, hi) in zip(scale, scale.dropFirst()) where amount > lo.0 {
                let t = min(1, log2(amount / lo.0))
                loss = lo.1 + t * (hi.1 - lo.1)
            }
        }
        return Self(Triplet(loss, -1.4, -1.4), Triplet(14.07, 0, 0.1), Triplet(0.26, 1, 1))
    }
    static func stock(_ id: String) -> Self? {
        let neutral = Triplet(repeating: 0.1)
        switch id {
        case "CCD2008.IP5": return grade(0.125)
        case "T3.5219E", "T3.8552E", "GHALF.500T":
            return Self(Triplet(-3.3, -3, -3.2), Triplet(8, 0, -3.3), neutral)
        case "T3.5205E", "T3.5207E", "T3.EK100L", "T3.PR400L", "T3.400TX", "T3.U400L":
            return Self(Triplet(-4.25, -1.4, -1.4), Triplet(8, 0, 0), neutral)
        case "GHALF.50D", "GHALF.250D":
            return Self(Triplet(-4.2, -1.4, -1.64679129), Triplet(12.6205357, 0, 0), neutral)
        case "U2.C100", "U2.G200", "U2.U400", "U2.XT400":
            return Self(Triplet(-4.45, -1.4, -1.4), Triplet(7.68, 0.2, 0.1), Triplet(0.12, 0.1, 0.1))
        default: return nil
        }
    }

    private func spread(_ input: CIImage, radius: Double) -> CIImage {
        guard radius > 0.001 else { return input }
        if !exponential { return FilmSignal.scatter(input, radius: radius) }
        let core = FilmSignal.scatter(input, radius: max(0.5, radius * 0.35))
        let mid = FilmSignal.scatter(input, radius: max(0.5, radius * 0.85))
        let far = FilmSignal.scatter(input, radius: max(0.5, radius * 1.75))
        return FilmSignal.add(
            FilmSignal.add(FilmSignal.scale(core, 0.50), FilmSignal.scale(mid, 0.32)), FilmSignal.scale(far, 0.18))
    }

    func apply(to input: CIImage) -> CIImage {
        guard sensitivity.sum() > 1e-6 else { return input }
        let weights = sensitivity / sensitivity.sum()
        let tint = weights * 1.95 + Triplet(repeating: 0.35)
        let gains = Triplet(exp2(stops.x), exp2(stops.x + stops.y), exp2(stops.sum())) * tint
        let channel = CIVector(x: weights.x, y: weights.y, z: weights.z, w: 0)
        let seed = input.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": channel, "inputGVector": channel, "inputBVector": channel,
            ])
        let unit = input.extent.width / 1000
        let sizes = Triplet(blur.x, blur.x + blur.y, blur.sum()) * unit
        var response = input
        var shared = [Double: CIImage]()
        for c in 0..<3 {
            let radius = max(0, sizes[c])
            let layer = shared[radius] ?? spread(seed, radius: radius)
            shared[radius] = layer
            var mask = Triplet(repeating: 0)
            mask[c] = gains[c]
            response = FilmSignal.add(response, FilmSignal.rgb(layer, mask.x, mask.y, mask.z))
        }
        switch correction {
        case .none: return response
        case .white: return FilmSignal.rgb(response, 1 / (1 + gains.x), 1 / (1 + gains.y), 1 / (1 + gains.z))
        case .color:
            // Uniform illumination adds g·wᵀ to the identity. Its rank-one
            // inverse avoids a determinant and a second image evaluation.
            let factor = gains / (1 + (gains * weights).sum())
            func row(_ index: Int) -> CIVector {
                var vector = weights * -factor[index]
                vector[index] += 1
                return CIVector(x: vector.x, y: vector.y, z: vector.z, w: 0)
            }
            return response.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": row(0), "inputGVector": row(1), "inputBVector": row(2),
                ]
            ).cropped(to: input.extent)
        }
    }
}

extension FilmSignal {
    static func scatter(_ source: CIImage, radius: Double) -> CIImage {
        guard radius.isFinite, radius > 0.001 else { return source }
        // Reduce the working grid for the long tail only. Clamp before
        // resizing so partial edge pixels cannot darken the outermost band.
        var factor = 1.0
        let shortest = min(source.extent.width, source.extent.height)
        while radius / factor > 12 && factor < 64 && shortest / factor > 16 { factor *= 2 }
        if factor == 1 { return blur(source, radius) }
        let box = source.extent.applying(.init(scaleX: 1 / factor, y: 1 / factor)).integral
        let reduced = source.clampedToExtent().transformed(by: .init(scaleX: 1 / factor, y: 1 / factor)).cropped(
            to: box)
        return blur(reduced, min(radius / factor, 128)).clampedToExtent()
            .transformed(by: .init(scaleX: factor, y: factor)).cropped(to: source.extent)
    }
}

extension FilmHalation {
    init?(archive: ArchiveEffects.Row) {
        func triple(_ keys: [String], _ valid: ClosedRange<Double>) -> Triplet? {
            let values = keys.compactMap { ArchiveEffects.number(archive[$0]) }
            guard values.count == 3, values.allSatisfy(valid.contains) else { return nil }
            return Triplet(values[0], values[1], values[2])
        }
        guard let ev = triple(["reflectionExposureLost", "greenExposureLost", "blueExposureLost"], -20...0),
            let blur = triple(["baseBlurAmount", "greenBlurAmount", "blueBlurAmount"], -30...30),
            let base = triple(["baseRed", "baseGreen", "baseBlue"], 0...1), base.sum() > 1e-6
        else { return nil }
        let correction: Correction
        switch (archive["correctionMode"] as? String)?.lowercased() {
        case "none": correction = .none
        case "white", "whitebalance": correction = .white
        default: correction = .color
        }
        self.init(
            ev, blur, base, exponential: (archive["blurKind"] as? String)?.lowercased() != "gaussian",
            correction: correction)
    }
    var gradeLevel: Double? {
        TextureGrades.halation.levels.first { level in
            guard let grade = Self.grade(level) else { return false }
            return abs(grade.stops.x - stops.x) < 0.0001 && abs(grade.blur.x - blur.x) < 0.0001
        }
    }
}

extension ArchiveEffects {
    static func triplet(_ input: Any?, within range: ClosedRange<Double>) -> SIMD3<Double>? {
        guard let row = input as? [Any], row.count == 3 else { return nil }
        let a = row.compactMap(number)
        guard a.count == 3, a.allSatisfy(range.contains) else { return nil }
        return SIMD3(a[0], a[1], a[2])
    }
    static func matrix(_ input: Any?, within range: ClosedRange<Double>) -> [SIMD3<Double>]? {
        guard let rows = input as? [Any], rows.count == 3 else { return nil }
        let result = rows.compactMap { triplet($0, within: range) }
        return result.count == 3 ? result : nil
    }
}

extension HighlightDiffusion {
    init?(archive: ArchiveEffects.Row) {
        guard let reference = ArchiveEffects.number(archive["referenceLongEdge"]), (1...65536).contains(reference),
            let scale = ArchiveEffects.number(archive["radiusScale"]), (0.01...4).contains(scale),
            let radii = ArchiveEffects.matrix(archive["radii"], within: 0...2048),
            let scattering = ArchiveEffects.matrix(archive["scattering"], within: 0...1),
            scattering.allSatisfy({ $0.sum() <= 0.5 })
        else { return nil }
        self.init(referenceLongEdge: reference, radiusScale: scale, radii: radii, scattering: scattering)
    }
}

/// Only light that travels into a darker neighbour is returned. This layer is
/// independent of the photographer's four-level halation selector.
struct EdgeHalation: Codable, Equatable, Sendable {
    typealias Triple = SIMD3<Double>
    var amount: Double
    let referenceLongEdge: Double
    let radii, weights: [Triple]
    let gains: Triple
    let sourceMatrix, returnMatrix: [Triple]
    let edgeContrast: SIMD2<Double>
    let haloResponseRGB: Triple

    static let g1 = profile(forBorder: false)
    static let border120A = profile(forBorder: true)
    private static func profile(forBorder: Bool) -> Self {
        let red = Triple(1, 0, 0)
        let identity = [red, Triple(0, 1, 0), Triple(0, 0, 1)]
        return Self(
            amount: forBorder ? 0.55 : 0.10, referenceLongEdge: 4032,
            radii: [
                Triple(0.48, 1.75, 12.61097748523622), Triple(0.83, 2.08, 11.682294229822833), Triple(1.2, 3, 6),
            ],
            weights: [
                Triple(0, 0.15168825656698842, 0.8483117434330116),
                Triple(0, 0.1440046956406818, 0.8559953043593181), red,
            ],
            gains: Triple(0.428, forBorder ? 0.17 : 0, 0),
            sourceMatrix: [red, red, identity[2]],
            returnMatrix: forBorder
                ? identity : [Triple(0.951204, 0, 0), Triple(0.217098, 1, 0), Triple(0.056003, 0, 1)],
            edgeContrast: SIMD2(0.02, 0.10),
            haloResponseRGB: forBorder ? Triple(1, 0.4, 0.12) : Triple(repeating: 1))
    }

    func apply(to image: CIImage) -> CIImage {
        guard amount > 0, amount <= 1, referenceLongEdge > 0, edgeContrast.x < edgeContrast.y,
            radii.count == 3, weights.count == 3, sourceMatrix.count == 3, returnMatrix.count == 3
        else { return image }
        let scale = max(image.extent.width, image.extent.height) / referenceLongEdge
        var reflected: CIImage?
        for c in 0..<3 where gains[c] > 0 {
            let src = sourceMatrix[c]
            let projection = CIVector(x: src.x, y: src.y, z: src.z, w: 0)
            let seed = FilmSignal.positive(
                image.applyingFilter(
                    "CIColorMatrix",
                    parameters: [
                        "inputRVector": projection, "inputGVector": projection, "inputBVector": projection,
                    ]))
            var scattered: CIImage?
            for i in 0..<3 where weights[c][i] > 0 {
                let sample = FilmSignal.scatter(seed, radius: radii[c][i] * scale)
                let band = FilmSignal.scale(sample, weights[c][i])
                scattered = scattered.map { FilmSignal.add($0, band) } ?? band
            }
            guard let h = scattered else { continue }
            let excess = FilmSignal.positive(FilmSignal.add(h, FilmSignal.scale(seed, -1)))
            let denominator = FilmSignal.positive(FilmSignal.add(h, seed), minimum: 0.000001)
            let contrast = denominator.applyingFilter(
                "CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: excess])
            let light = FilmSignal.multiply(excess, FilmSignal.smooth(contrast, edgeContrast.x, edgeContrast.y))
            let gain = gains[c] * amount
            let column = Triple(returnMatrix[0][c] * gain, returnMatrix[1][c] * gain, returnMatrix[2][c] * gain)
            let returned = FilmSignal.rgb(light, column.x, column.y, column.z)
            reflected = reflected.map { FilmSignal.add($0, returned) } ?? returned
        }
        guard var delta = reflected else { return image }
        // Attenuate added light only. A signed colour correction may also
        // reduce one of the channels near the edge.
        if haloResponseRGB != Triple(repeating: 1) {
            let v = haloResponseRGB - Triple(repeating: 1)
            delta = FilmSignal.add(delta, FilmSignal.rgb(FilmSignal.positive(delta), v.x, v.y, v.z))
        }
        return FilmSignal.add(image, delta).cropped(to: image.extent)
    }
}

extension FilmSignal {
    /// Preserve values above diffuse white while rejecting negative flux.
    static func positive(_ image: CIImage, minimum: Double = 0) -> CIImage {
        image.applyingFilter(
            "CIColorClamp",
            parameters: [
                "inputMinComponents": CIVector(x: minimum, y: minimum, z: minimum, w: 0),
                "inputMaxComponents": CIVector(x: 65504, y: 65504, z: 65504, w: 1),
            ])
    }

    /// The 120A settings belong to the print, independently of the negative.
    /// Feather the edge treatment into the unmodified picture area.
    static func printHalation(_ image: CIImage, opening: CGRect) -> CIImage {
        guard !opening.isEmpty else { return image }
        let response = FilmHalation(
            SIMD3(-6.71, -1.4, -1.4), SIMD3(15.2, 2, 1),
            SIMD3(1, 0.47, 0.1), correction: .none)
        let expanded = EdgeHalation.border120A.apply(to: response.apply(to: image))
        let black = CIImage(color: .black).cropped(to: opening)
        let mask = black.composited(over: CIImage(color: .white).cropped(to: image.extent))
        let feather = max(1, image.extent.width * 0.006)
        let treated = mix(image, expanded, mask: blur(mask, feather))
        // Request only the four bands that intersect the edge. On a large
        // photo the interior needs no additional blur or colour conversion.
        let extent = image.extent
        let margin = ceil(4 * feather)
        let center = opening.insetBy(dx: margin, dy: margin)
        guard !center.isEmpty else { return treated }
        var output = image
        var remaining = extent
        for edge in [CGRectEdge.minXEdge, .maxXEdge, .minYEdge, .maxYEdge] {
            let amount: CGFloat
            switch edge {
            case .minXEdge: amount = center.minX - remaining.minX
            case .maxXEdge: amount = remaining.maxX - center.maxX
            case .minYEdge: amount = center.minY - remaining.minY
            case .maxYEdge: amount = remaining.maxY - center.maxY
            }
            let (band, rest) = remaining.divided(atDistance: amount, from: edge)
            output = treated.cropped(to: band).composited(over: output)
            remaining = rest
        }
        return output.cropped(to: extent)
    }
}

extension EdgeHalation {
    init?(archive: ArchiveEffects.Row) {
        guard let amount = ArchiveEffects.number(archive["amount"]), (0...1).contains(amount),
            let ref = ArchiveEffects.number(archive["referenceLongEdge"]), (1...65536).contains(ref),
            let radii = ArchiveEffects.matrix(archive["radii"], within: 0...2048),
            let weights = ArchiveEffects.matrix(archive["weights"], within: 0...1),
            weights.allSatisfy({ $0.sum() <= 1.001 }),
            let gains = ArchiveEffects.triplet(archive["gains"], within: 0...4),
            let source = ArchiveEffects.matrix(archive["sourceMatrix"], within: -4...4),
            let back = ArchiveEffects.matrix(archive["returnMatrix"], within: -4...4),
            let edge = archive["edgeContrast"] as? [Any], edge.count == 2,
            let lo = ArchiveEffects.number(edge[0]), let hi = ArchiveEffects.number(edge[1]),
            lo >= 0, hi <= 1, hi - lo > 0.000001,
            let response = ArchiveEffects.triplet(archive["haloResponseRGB"], within: 0...1)
        else { return nil }
        self.init(
            amount: amount, referenceLongEdge: ref, radii: radii, weights: weights, gains: gains,
            sourceMatrix: source,
            returnMatrix: back, edgeContrast: SIMD2(lo, hi), haloResponseRGB: response)
    }
}
