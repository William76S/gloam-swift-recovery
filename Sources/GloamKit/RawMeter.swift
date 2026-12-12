import Foundation

/// Inputs retained with the negative, so changing a film does not require
/// resampling a developed JPEG or interrogating the current device.
struct RawMeter: Codable, Equatable, Sendable {
    let shutterSeconds: Double?
    let sceneEV: Double?
    let flash: Bool
    let proRAW: Bool

    init(_ tags: PhotoMetadata?, flash: Bool, proRAW: Bool) {
        self.flash = flash
        self.proRAW = proRAW
        shutterSeconds = tags?.shutter.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let t = shutterSeconds, let speed = tags?.iso, speed > 0,
            let f = tags?.aperture, f.isFinite, f > 0
        {
            let value = log2(f * f / t) - log2(Double(speed) / 100)
            sceneEV = value.isFinite ? value : nil
        } else {
            sceneEV = nil
        }
    }

    /// Camera tables use piecewise linear segments and hold their first
    /// and last values outside the recorded scene range.
    struct Curve {
        let points: [(Double, Double)]
        init(_ values: [(Double, Double)]) { points = values }
        func value(at x: Double) -> Double {
            guard x.isFinite, let last = points.last else { return 0 }
            guard let i = points.firstIndex(where: { x <= $0.0 }) else { return last.1 }
            let b = points[i]
            guard i > 0 else { return b.1 }
            let a = points[i - 1]
            return a.1 + (b.1 - a.1) * ((x - a.0) / (b.0 - a.0))
        }
    }

    static let compact = Curve([
        (0, -4), (2.5, -1.1), (8, -0.6), (11.5, -0.6), (12.8, -0.4), (14.96, -0.2), (16.53, -0.2),
    ])
    static let ccd12 = Curve([
        (0, -4), (2.5, -1.1), (6.87, -0.3), (8.87, -0.2), (9.87, -0.2), (14.96, -0.2), (16.53, -0.2),
    ])
    static let grd = Curve([
        (0, -4), (2.5, -1.1), (7.43, -0.71), (8.87, -0.2), (9.87, -0.2), (14.96, -0.2), (16.53, -0.2),
    ])
    static let fx = Curve([
        (1, -4), (1.6, -2), (4, -1.3), (8, -0.2), (10, 0), (12, 0), (14, 0), (16, 0),
    ])
    static let half = Curve([
        (0, -3), (2.87, -2.9), (6.31, -1), (9.76, -0.6), (11.7, -0.5), (12.2, -0.45), (14.01, -0.45),
        (16.53, -0.35),
    ])
    static let t3 = Curve([
        (0.1, -5), (2.3, -2.5), (3, -0.5), (7.87, -0.35), (9.87, -0.2), (12.59, 0), (14.96, 0.05), (16.53, 0.1),
    ])
    static let ek100 = Curve([
        (0.1, -5), (2.3, -2.5), (3, -0.25), (7.87, -0.2), (9.87, -0.1), (12.59, 0), (14.96, 0.05), (16.53, 0.1),
    ])
    static let u2 = Curve([(3.71, -0.5), (12.59, -0.4), (14.96, -0.35), (16.53, -0.25)])
    static let cp200 = Curve([(6, -1), (7, -0.9), (9.6, -0.55), (11.09, -0.1), (14.47, 0.05), (16.53, 0)])
    static let proCompensation = Curve([(0, 2.25), (2.5, 2.25), (4.75, 1.25), (6.25, 0), (16.5, 0)])

    // These two curves are indexed by exposure time in seconds, not EV.
    static let u400Light = Curve([
        (0.0005, -0.311525), (0.00075, -0.340807), (0.001, -0.352594), (0.0015, -0.457972),
        (0.002, -0.513602), (0.003, -0.729569), (0.004, -0.8424), (0.005, -0.981304),
        (0.006, -1.284978), (0.0085, -1.585607), (0.01, -1.478993), (0.0125, -1.400781), (0.033333, -1.4),
    ])
    static let u400Flash = Curve([
        (0.0005, -0.101111), (0.00109072, -0.23728), (0.00187808, -0.472687), (0.00212304, -0.521626),
        (0.00289032, -0.598552), (0.0033312, -0.669129), (0.02, -1.3),
    ])

    func exposure(for filmID: String, variant: FilmVariant? = nil) -> Double {
        let curve: Curve
        let flashEV: Double
        var base = 0.0
        if filmID == "T3.U400L" || variant == .ek100Third {
            let t = shutterSeconds ?? 0
            let bias: Double
            if t <= 0.0005 {
                bias = flash ? -0.00003354626279 : -0.289854
            } else {
                bias = (flash ? Self.u400Flash : Self.u400Light).value(at: t)
            }
            return bias + sourceBias
        }
        if variant == .halfTungsten {
            let older = Curve([(0.1, -5), (2.87, -1.2), (7.87, -0.3), (9.87, -0.3), (14.96, -0.3), (16.53, -0.3)])
            return flash ? -0.6 : (sceneEV.map(older.value) ?? 0) + sourceBias
        }
        switch filmID {
        case "T3.EK100L": curve = Self.ek100; flashEV = 0.1
        case "U2.C100" where variant == .c100First: curve = Self.u2; flashEV = -0.6
        case "U2.C100", "U2.CP200": curve = Self.cp200; flashEV = -0.7
        default:
            switch filmID.split(separator: ".").first {
            case "CCD2008": curve = Self.compact; flashEV = -0.5
            case "CCD12": curve = Self.ccd12; flashEV = -0.5
            case "GRD", "G1", "M72": curve = Self.grd; flashEV = 0.1
            case "T3": curve = Self.t3; flashEV = -0.2
            case "GHALF": curve = Self.half; flashEV = -0.4
            case "U2": curve = Self.u2; flashEV = -0.6
            case "FX": curve = Self.fx; flashEV = 0; base = -0.18
            default: return 0
            }
        }
        if flash { return base + flashEV }
        return base + (sceneEV.map(curve.value) ?? 0) + sourceBias
    }

    private var sourceBias: Double {
        guard proRAW, !flash, let sceneEV else { return 0 }
        return Self.proCompensation.value(at: sceneEV)
    }
}

extension Recipe {
    var usesMeter: Bool {
        opticalModel == .pipeline && (processingRevision == 5 || processingRevision == 6 || usesLUTProfiles)
            && !filmID.hasPrefix("HF20.")
    }

    /// Meter only at capture or when switching camera. A stored exposure,
    /// including explicit zero, is always authoritative on reopening.
    mutating func meterNegative(_ tags: PhotoMetadata?) {
        guard usesMeter, savedRaw?.exposure == nil, ev == 0, captureMeter == nil else { return }
        applyMeter(RawMeter(tags, flash: flashFired == true, proRAW: appleProRAW == true))
    }
    mutating func applyMeter(_ meter: RawMeter) {
        ev = meter.exposure(for: filmID, variant: variant)
        captureMeter = meter
    }

    /// The automatic part belongs to RAW development. A processed
    /// companion JPEG already contains the camera's exposure choice.
    var effectiveExposure: Double { rawDevelopment == false && captureMeter != nil ? 0 : ev }
}
