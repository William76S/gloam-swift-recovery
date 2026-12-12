import CoreImage
import Foundation

/// Camera-specific decoder settings used by a stored negative. Absent
/// fields must leave the decoder's own defaults intact.
struct RawDevelopment: Codable, Equatable, Sendable {
    var decoderVersion: String?
    var scaleFactor: Float?
    var exposure, baselineExposure, neutralTemperature, neutralTint, shadowBias: Float?
    var localToneMapAmount, boostAmount, boostShadowAmount, contrastAmount, sharpnessAmount: Float?
    var detailAmount, moireReductionAmount, colorNoiseReductionAmount, luminanceNoiseReductionAmount: Float?
    var extendedDynamicRangeAmount: Float?
    var gamutMapping, lensCorrection: Bool?

    func selectDecoder(_ raw: CIRAWFilter) {
        if let decoderVersion,
            let supported = raw.supportedDecoderVersions.first(where: { $0.rawValue == decoderVersion })
        {
            raw.decoderVersion = supported
        }
    }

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
        let versions = ["none", "6", "6.dng", "7", "7.dng", "8", "8.dng", "9", "9.dng"]
        if let name = archive["decoderVersion"] as? String {
            let id = name.lowercased().replacingOccurrences(of: "version", with: "").replacingOccurrences(
                of: ".dng", with: "dng")
            decoderVersion = versions.dropFirst().first { $0.replacingOccurrences(of: ".dng", with: "dng") == id }
        } else if let number = ArchiveEffects.number(archive["decoderVersion"]), let raw = Int(exactly: number),
            raw > 0, raw < versions.count
        {
            decoderVersion = versions[raw]
        }
        scaleFactor = number("scaleFactor", 0.0001...1)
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
        if usesMeter { settings.fillDefaults(for: self) }
        if settings.exposure != nil || captureMeter != nil || ev != 0 || (usesMeter && rawDevelopment == true) {
            settings.exposure = Float(ev)
        }
        if settings.neutralTemperature != nil || temperature != 0 {
            settings.neutralTemperature = Float(colorTemperature)
        }
        if settings.neutralTint != nil || tint != 0 { settings.neutralTint = Float(tint * 100) }
        fillWhiteBalance(&settings)
        return settings == RawDevelopment() ? nil : settings
    }
}

extension RawDevelopment {
    /// Layer the camera and stock defaults under any recorded settings.
    /// Fields without a preset retain the system decoder's value.
    mutating func fillDefaults(for recipe: Recipe) {
        let scale: Float
        let sharpness: Float
        switch recipe.camera.id {
        case "CCD2008":
            switch recipe.filmID {
            case "CCD2008.IP5": scale = 0.8
            case "CCD2008.Z110": scale = 1
            default: scale = 0.57
            }
            sharpness = 0.01
        case "CCD12": scale = 1; sharpness = 0.05
        case "FX":
            scale = 1; sharpness = 0.3
            if boostAmount == nil { boostAmount = recipe.filmID == "FX.NCR" || recipe.variant != nil ? 1 : 0 }
        case "G1", "GRD", "M72": scale = 1; sharpness = 0.4
        case "GHALF": scale = 0.82; sharpness = 0.01
        case "T3" where recipe.usesShutterLookup:
            scale = 1
            sharpness = recipe.filmID == "T3.U400L" ? 0.27 : 0.30
            if baselineExposure == nil { baselineExposure = 0 }
            if boostAmount == nil { boostAmount = 0 }
        case "U2" where recipe.usesU2V2:
            scale = 1; sharpness = 0
            if baselineExposure == nil { baselineExposure = -0.4 }
            if boostAmount == nil { boostAmount = 0 }
        case "T3": scale = 0.98; sharpness = 0.02
        case "U2": scale = 0.75; sharpness = 0.02
        default: return
        }
        if scaleFactor == nil { scaleFactor = scale }
        if sharpnessAmount == nil { sharpnessAmount = sharpness }
        let fx = recipe.camera.id == "FX"
        if detailAmount == nil && !fx && !recipe.usesShutterLookup { detailAmount = 0 }
        if decoderVersion == nil && (fx || recipe.camera.id == "G1" || recipe.usesShutterLookup || recipe.usesU2V2)
        {
            decoderVersion = "8.dng"
        }
        if colorNoiseReductionAmount == nil { colorNoiseReductionAmount = 1 }
        if !fx && extendedDynamicRangeAmount == nil { extendedDynamicRangeAmount = 0 }
        if gamutMapping == nil { gamutMapping = true }
        let pro = recipe.appleProRAW == true
        if shadowBias == nil { shadowBias = pro ? -0.8 : 0 }
        if localToneMapAmount == nil { localToneMapAmount = pro ? 1 : 0 }

    }
}
