import CoreImage
import Foundation

/// Camera-specific decoder settings used by a stored negative. Absent
/// fields must leave the decoder's own defaults intact.
struct RawDevelopment: Codable, Equatable, Sendable {
    var exposure, baselineExposure, neutralTemperature, neutralTint, shadowBias: Float?
    var localToneMapAmount, boostAmount, boostShadowAmount, contrastAmount, sharpnessAmount: Float?
    var detailAmount, moireReductionAmount, colorNoiseReductionAmount, luminanceNoiseReductionAmount: Float?
    var extendedDynamicRangeAmount: Float?
    var gamutMapping, lensCorrection: Bool?

    func apply(to raw: CIRAWFilter) {
        if let exposure { raw.exposure = exposure }
        if let baselineExposure { raw.baselineExposure = baselineExposure }
        if let neutralTemperature { raw.neutralTemperature = neutralTemperature }
        if let neutralTint { raw.neutralTint = neutralTint }
        if let shadowBias { raw.shadowBias = shadowBias }
        if let localToneMapAmount, raw.isLocalToneMapSupported { raw.localToneMapAmount = localToneMapAmount }
        if let boostAmount { raw.boostAmount = boostAmount }
        if let boostShadowAmount { raw.boostShadowAmount = boostShadowAmount }
        if let contrastAmount, raw.isContrastSupported { raw.contrastAmount = contrastAmount }
        if let sharpnessAmount, raw.isSharpnessSupported { raw.sharpnessAmount = sharpnessAmount }
        if let detailAmount, raw.isDetailSupported { raw.detailAmount = detailAmount }
        if let moireReductionAmount, raw.isMoireReductionSupported {
            raw.moireReductionAmount = moireReductionAmount
        }
        if let colorNoiseReductionAmount, raw.isColorNoiseReductionSupported {
            raw.colorNoiseReductionAmount = colorNoiseReductionAmount
        }
        if let luminanceNoiseReductionAmount, raw.isLuminanceNoiseReductionSupported {
            raw.luminanceNoiseReductionAmount = luminanceNoiseReductionAmount
        }
        if let extendedDynamicRangeAmount { raw.extendedDynamicRangeAmount = extendedDynamicRangeAmount }
        if let gamutMapping { raw.isGamutMappingEnabled = gamutMapping }
        if let lensCorrection, raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = lensCorrection }
    }
}

extension RawDevelopment {
    init?(archive: ArchiveEffects.Row) {
        func number(_ key: String, _ range: ClosedRange<Double> = 0...1) -> Float? {
            guard let x = ArchiveEffects.number(archive[key]), range.contains(x) else { return nil }
            return Float(x)
        }
        self.init()
        exposure = number("exposure", -5...5)
        baselineExposure = number("baselineExposure", -10...10)
        neutralTemperature = number("neutralTemperature", 2000...9000)
        neutralTint = number("neutralTint", -100...100)
        shadowBias = number("shadowBias", -1...1)
        localToneMapAmount = number("localToneMapAmount")
        boostAmount = number("boostAmount")
        boostShadowAmount = number("boostShadowAmount")
        contrastAmount = number("contrastAmount")
        sharpnessAmount = number("sharpnessAmount")
        detailAmount = number("detailAmount")
        moireReductionAmount = number("moireReductionAmount")
        colorNoiseReductionAmount = number("colorNoiseReductionAmount")
        luminanceNoiseReductionAmount = number("luminanceNoiseReductionAmount")
        extendedDynamicRangeAmount = number("extendedDynamicRangeAmount")
        gamutMapping = ArchiveEffects.flag(archive["isGamutMappingEnabled"])
        lensCorrection = ArchiveEffects.flag(archive["isLensCorrectionEnabled"])
        if self == Self() { return nil }
    }
}

extension Recipe {
    public var colorTemperature: Double { 5500 + temperature * (usesToneResponse ? 3500 : 2300) }

    /// Keep an explicitly stored zero distinct from an unspecified raw value.
    var negativeSettings: RawDevelopment? {
        guard usesToneResponse else { return nil }
        var settings = savedRaw ?? RawDevelopment()
        if settings.exposure != nil || ev != 0 { settings.exposure = Float(ev) }
        if settings.neutralTemperature != nil || temperature != 0 {
            settings.neutralTemperature = Float(colorTemperature)
        }
        if settings.neutralTint != nil || tint != 0 { settings.neutralTint = Float(tint * 100) }
        return settings == RawDevelopment() ? nil : settings
    }
}
