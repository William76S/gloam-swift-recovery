import Foundation
import CoreImage

/// Measured before applying any film look. Editing exposure does not change
/// the scene brightness that was used to choose a balance curve.
struct RawWhiteBalance: Codable, Equatable, Sendable {
    let kelvin: Double
    let tint: Double
    let sceneEV: Double?

    init?(kelvin: Double, tint: Double, sceneEV: Double?) {
        guard kelvin.isFinite, (1000...50000).contains(kelvin), tint.isFinite,
            abs(tint) <= 1000
        else { return nil }
        self.kelvin = kelvin
        self.tint = tint
        self.sceneEV = sceneEV.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// Each EV row stores corrections at the same input values. Interpolate
/// along the row first and then between adjacent EV levels.
struct BalanceProfile {
    enum Calibration { case standard, flashTemperatureOnly, none }
    struct Axis {
        typealias Points = [(Double, Double)]
        var ambient: Points = []
        var flash: Points = []
        var byExposure: [(Double, Points)] = []

        func bias(_ x: Double, firing: Bool, ev: Double?) -> Double {
            if firing { return RawMeter.Curve(flash).value(at: x) }
            guard let first = byExposure.first else {
                return RawMeter.Curve(ambient).value(at: x)
            }
            guard let ev, ev.isFinite, ev > first.0 else {
                return RawMeter.Curve(first.1).value(at: x)
            }
            var lo = first
            for hi in byExposure.dropFirst() {
                if ev <= hi.0 {
                    let a = RawMeter.Curve(lo.1).value(at: x)
                    let b = RawMeter.Curve(hi.1).value(at: x)
                    return a + (b - a) * ((ev - lo.0) / (hi.0 - lo.0))
                }
                lo = hi
            }
            return RawMeter.Curve(lo.1).value(at: x)
        }
    }

    var calibration: Calibration = .standard
    var usesCorrections = true
    var flash: (Double, Double)?
    var temperature = Axis()
    var tint = Axis()

    func resolve(_ input: RawWhiteBalance, firing: Bool, device: DeviceCalibration?) -> (
        kelvin: Double, tint: Double
    ) {
        let calibrated = device == .seventeen && calibration != .none
        let dk: Double = calibrated && (firing || calibration != .flashTemperatureOnly) ? 441 : 0
        let dt: Double = calibrated ? 6 : 0
        // A flash preset is the reference white. Its correction still depends
        // on the original decoder reading, before the preset replaces it.
        let white = firing ? flash : nil
        let k = (white?.0 ?? input.kelvin) + (white == nil ? 0 : dk)
        let t = (white?.1 ?? input.tint) + (white == nil ? 0 : dt)
        let x = input.kelvin - dk
        let y = input.tint - dt
        return (
            k + temperature.bias(x, firing: firing, ev: input.sceneEV),
            t + tint.bias(y, firing: firing, ev: input.sceneEV)
        )
    }
}

extension Recipe {
    var usesWhiteBalanceProfiles: Bool { usesMeter && (processingRevision == 6 || usesLUTProfiles) }

    mutating func readWhiteBalance(_ filter: CIRAWFilter?, metadata: PhotoMetadata?) {
        guard usesWhiteBalanceProfiles, let filter else { return }
        negativeSettings?.selectDecoder(filter)
        let ev =
            captureMeter?.sceneEV
            ?? RawMeter(metadata, flash: flashFired == true, proRAW: appleProRAW == true).sceneEV
        balanceInput = RawWhiteBalance(
            kelvin: Double(filter.neutralTemperature), tint: Double(filter.neutralTint), sceneEV: ev)
    }

    private var automaticWhite: (kelvin: Double, tint: Double)? {
        guard usesWhiteBalanceProfiles, let balanceInput else { return nil }
        return BalanceProfile.lookup(variant?.rawValue ?? filmID)
            .resolve(balanceInput, firing: flashFired == true, device: calibration)
    }

    var displayedTemperature: Double {
        guard rawDevelopment == true, temperature == 0, savedRaw?.neutralTemperature == nil,
            let value = automaticWhite
        else {
            return temperature
        }
        return min(1, max(-1, (value.kelvin - 5500) / 3500))
    }

    var displayedTint: Double {
        guard rawDevelopment == true, tint == 0, savedRaw?.neutralTint == nil, let value = automaticWhite else {
            return tint
        }
        return min(1, max(-1, value.tint / 100))
    }

    func fillWhiteBalance(_ settings: inout RawDevelopment) {
        guard usesWhiteBalanceProfiles, let input = balanceInput else { return }
        let profile = BalanceProfile.lookup(variant?.rawValue ?? filmID)
        guard profile.usesCorrections else { return }
        let white = profile.resolve(input, firing: flashFired == true, device: calibration)
        if settings.neutralTemperature == nil && white.kelvin.isFinite {
            settings.neutralTemperature = Float(min(9000, max(2000, white.kelvin)))
        }
        if settings.neutralTint == nil && white.tint.isFinite {
            settings.neutralTint = Float(min(100, max(-100, white.tint)))
        }
    }

    // A user choosing 5500 K or zero tint overrides automatic white balance
    // for that axis only.
    mutating func editTemperature(_ amount: Double) {
        temperature = amount
        guard usesWhiteBalanceProfiles, balanceInput != nil else { return }
        if savedRaw == nil { savedRaw = RawDevelopment() }
        let value = Float(colorTemperature)
        savedRaw?.neutralTemperature = value
    }

    mutating func editTint(_ amount: Double) {
        tint = amount
        guard usesWhiteBalanceProfiles, balanceInput != nil else { return }
        if savedRaw == nil { savedRaw = RawDevelopment() }
        savedRaw?.neutralTint = Float(tint * 100)
    }
}
