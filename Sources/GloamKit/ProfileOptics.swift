import Foundation
import CoreImage

/// Original captures exist in two generations. Absence of this key identifies
/// recipes written by earlier builds of this reconstruction.
public enum OpticalModel: String, Codable, Sendable {
    case legacy, pipeline
}

struct LensProfile: Sendable {
    enum Kind: Sendable {
        case measured(String)
        case table(EdgeResponse)
        case radial
    }
    let kind: Kind
    let strength: Double
    let center: Double
    let feather: Double
    let falloff: Double
    init(_ kind: Kind, _ strength: Double, _ center: Double = 0.2, _ feather: Double = 1, _ falloff: Double = 0.7) {
        self.kind = kind
        self.strength = strength
        self.center = center
        self.feather = feather
        self.falloff = falloff
    }
}

struct ProfileOptics: Sendable {
    struct Sharpen: Sendable {
        let radius: Double
        let amount: Double
        let beforeTexture: Bool
        init(_ radius: Double, _ amount: Double, beforeTexture: Bool = false) {
            self.radius = radius
            self.amount = amount
            self.beforeTexture = beforeTexture
        }
    }
    struct Grain: Sendable {
        let texture: String
        let scale: Double
        let gain: Double
        init(_ texture: String, _ scale: Double, _ gain: Double = 1) {
            self.texture = texture; self.scale = scale; self.gain = gain
        }
    }
    var sharpen: Sharpen?
    var lens: LensProfile?
    var grain: Grain?
    var shadow: Grain?
    var usesBaseGrain = true

    /// Recovered resource associations and scalar defaults. Unresolved
    /// encodings keep the reconstruction's fallback for the relevant stage.
    static func profile(_ id: String, model: OpticalModel, sensorResponse: Bool = false) -> Self {
        let camera = String(id.prefix(while: { $0 != "." }))
        let t3Lens = LensProfile.Kind.measured("05_T3_Vignette.png")
        let light = LensProfile.Kind.table(.light)
        var output = Self()
        if model == .legacy {
            switch camera {
            case "U2":
                output.grain = Grain("U2_grain2", 1.5, 1.2)
                output.shadow = Grain("ShaowGrain2", 1)
                output.lens = LensProfile(light, 0.68)
            case "T3":
                output.grain = Grain("T3_grain2", 1, 1.7)
                let names = [
                    "T3.5207E": "T3_ShaowGrain_5207", "T3.EK100L": "T3_ShaowGrain_EK100",
                    "T3.5205E": "ShaowGrain5205", "T3.8552E": "ShaowGrain8552", "T3.400TX": "ShaowGrainTX400",
                ]
                output.shadow = names[id].map { Grain($0, 1) }
                if ["T3.5207E", "T3.5205E", "T3.400TX"].contains(id) {
                    output.lens = LensProfile(.table(.t3), id == "T3.5205E" ? 0.78 : 0.68)
                }
                if id == "T3.8552E" { output.lens = LensProfile(.table(.lowCurve), 0.55, 0.25) }
            case "GHALF":
                output.grain = Grain("T3_grain2", 1, 1.7)
                output.lens =
                    id == "GHALF.500T"
                    ? LensProfile(.table(.blue), 1, 0.15, 1, 0.01) : LensProfile(.radial, 0.72, 0.1)
            case "GRD", "CCD12": output.lens = LensProfile(light, 0.68)
            case "FX": output.lens = LensProfile(.table(.fx), 0.68, 0.1)
            case "M72": output.lens = LensProfile(.table(.deepBlue), 1, 0.15, 1, 0.01)
            default: break
            }
            return output
        }
        switch camera {
        case "CCD2008":
            if id == "CCD2008.R51" {
                output.sharpen = Sharpen(1.28490691, 0.54)
                output.lens = LensProfile(.radial, 0.78, 0.2, 1, 1.49941)
                output.grain = Grain("CCD2008_1", 1, 0.567633929)
                output.shadow = Grain("CCD2008_ShadowGrain_STD", 1)
            } else {
                output.sharpen = id == "CCD2008.Z110" ? Sharpen(1.28490691, 0.1) : Sharpen(0.65, 0.3)
                output.lens = LensProfile(light, 0.603643013, 0.1)
            }
        case "CCD12":
            output.sharpen = Sharpen(0.9, 0.12)
            output.lens = LensProfile(sensorResponse ? .radial : light, 0.42, 0.30, 1, 1)
            output.usesBaseGrain = false
        case "T3":
            output.sharpen = Sharpen(2.6, id == "T3.400TX" ? 0.62 : 0.36, beforeTexture: true)
            output.lens = LensProfile(t3Lens, ["T3.5205E", "T3.EK100L"].contains(id) ? 0.78 : 0.68)
            output.usesBaseGrain = id == "T3.400TX"
            switch id {
            case "T3.5207E", "T3.5219E": output.shadow = Grain("T3_ShaowGrain_5207", 2)
            case "T3.EK100L": output.shadow = Grain("T3_ShaowGrain_EK100", 1.23)
            case "T3.400TX":
                output.shadow = Grain("ShaowGrainTX400", 1)
                output.grain = Grain("T3_grain_tx400", 1)
            default: output.shadow = Grain("T3_ShaowGrain_8552", 1.1)
            }
        case "U2":
            output.sharpen = Sharpen(2.6, 0.3)
            output.shadow = Grain("ShaowGrain2", 1)
            output.usesBaseGrain = ["U2.C100", "U2.CP200"].contains(id)
            if output.usesBaseGrain { output.grain = Grain("U2_grain2", 1.5, 0.65) }
            output.lens = LensProfile(light, 0.68)
        case "GHALF":
            output.sharpen = Sharpen(2.6, 0.15)
            output.grain = Grain("T3_grain3", 2, 0.45)
            output.lens = id == "GHALF.50D" ? LensProfile(.radial, 0.72, 0.1, 1, 1) : LensProfile(t3Lens, 0.68)
        case "M72", "G1":
            output.sharpen = Sharpen(1.2, 0.35)
            if camera == "M72" { output.lens = LensProfile(light, 0.85) }
        case "GRD":
            if ["GRD.MONO", "GRD.HIBW"].contains(id) {
                output.lens = LensProfile(.measured("01_GR4_Vignette.png"), 1.3)
                if id == "GRD.HIBW" { output.grain = Grain("T3_grain_tx400", 1.3, 1.7) }
            } else {
                output.lens = LensProfile(light, 0.68)
            }
            output.usesBaseGrain = id == "GRD.HIBW"
        case "FX":
            output.usesBaseGrain = false
        default: break
        }
        return output
    }
}

extension Recipe {
    var optics: ProfileOptics? {
        opticalModel.map { ProfileOptics.profile(filmID, model: $0, sensorResponse: usesSensorResponse) }
    }
    public var maximumSharpness: Double { opticalModel == nil ? 1.5 : 1 }
    public mutating func adoptCaptureOptics() {
        if opticalModel == nil {
            opticalModel = .pipeline
            sharpness = sharpness == 0 ? optics?.sharpen?.amount ?? 0 : min(1, sharpness / 1.5)
        }
        guard opticalModel == .pipeline else { return }
        let initial = processingRevision == nil
        guard
            initial || processingRevision == 2 || processingRevision == 3 || processingRevision == 4
                || processingRevision == 5 || processingRevision == 6
        else {
            return
        }
        processingRevision = 7
        if initial && contrast == 1 { contrast = defaultContrast }
    }
}

extension FilmRenderer {
    func sharpen(_ image: CIImage, recipe: Recipe) -> CIImage {
        guard recipe.sharpness > 0 else { return image }
        if let preset = recipe.optics?.sharpen {
            return image.clampedToExtent().applyingFilter(
                "CIUnsharpMask",
                parameters: [
                    kCIInputRadiusKey: preset.radius, kCIInputIntensityKey: recipe.sharpness,
                ]
            ).cropped(to: image.extent)
        }
        return image.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": recipe.sharpness])
    }
}
