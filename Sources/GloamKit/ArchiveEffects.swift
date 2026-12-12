import CoreImage
import Foundation
import ImageIO

/// A stored orientation applies to the sensor image only. A processed
/// picture or TIFF can already be upright and use an independent EXIF tag.
public struct NegativeGeometry: Codable, Equatable, Sendable {
    public let orientation: UInt32?
    public let flipHorizontal: Bool?
    public let flipVertical: Bool
    public let mirrorFront: Bool

    /// Old records used device position values. Pipeline metadata uses the
    /// eight EXIF orientations, including the four mirrored variants.
    static func legacyOrientation(_ value: Int?) -> UInt32? {
        switch value {
        case 2: return CGImagePropertyOrientation.down.rawValue
        case 3: return CGImagePropertyOrientation.right.rawValue
        case 4: return CGImagePropertyOrientation.left.rawValue
        default: return nil
        }
    }
    static func pipelineOrientation(_ value: Any?) -> UInt32? {
        if let raw = ArchiveEffects.number(value), raw.rounded() == raw, (1...8).contains(raw) {
            return UInt32(raw)
        }
        guard let label = value as? String else { return nil }
        let names = ["up", "upmirrored", "down", "downmirrored", "leftmirrored", "right", "rightmirrored", "left"]
        return names.firstIndex(of: label.lowercased()).map { UInt32($0 + 1) }
    }
    func apply(to image: CIImage, decoded: CGImagePropertyOrientation) -> CIImage {
        let mirrored: Bool
        switch decoded {
        case .upMirrored, .downMirrored, .leftMirrored, .rightMirrored: mirrored = true
        default: mirrored = false
        }
        let flip = flipHorizontal ?? (mirrorFront && !mirrored)
        switch (flip, flipVertical) {
        case (true, true): return image.oriented(.down)
        case (true, false): return image.oriented(.upMirrored)
        case (false, true): return image.oriented(.downMirrored)
        default: return image
        }
    }
}

/// Read the optional generation inputs and effect layers of a PipelineKit
/// capture. No file paths or Photos identifiers in the document are opened.
struct ArchiveEffects {
    typealias Row = [String: Any]
    private let inputs: Row
    private let adjustments: Row
    private let borders: Row
    private let crop: Row
    private let special: Row
    private let raw: Row
    private let capture: Row
    let legacy: Bool
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
            return nil
        }
        return n.doubleValue
    }
    static func flag(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
    static func layer(_ key: String, in collection: Row) -> Row? {
        guard let layer = collection[key] as? Row else { return nil }
        if flag(layer["enabled"]) == false { return [:] }
        return layer["parameters"] as? Row ?? layer
    }
    init(root: Row, meta: Row, inputs: Row) {
        self.inputs = inputs
        legacy = root["metadata"] == nil && root["pipelineKitEffectsMeta"] == nil && root["filmParam"] != nil
        let effects = (root["pipelineKitEffectsMeta"] ?? meta["pipelineKitEffectsMeta"]) as? Row ?? [:]
        adjustments = effects["adjustments"] as? Row ?? [:]
        borders = effects["borders"] as? Row ?? [:]
        let cropEffects = effects["crop"] as? Row ?? [:]
        let cropLayer = Self.layer("crop", in: cropEffects) ?? Self.layer("crop", in: effects)
        crop = cropLayer ?? [:]
        special = effects["specialEffects"] as? Row ?? [:]
        raw = adjustments["rawDevelop"] as? Row ?? [:]
        capture = inputs["capture"] as? Row ?? [:]
    }
    var mode: Any? { capture["captureMode"] ?? inputs["captureMode"] }

    func apply(to style: inout Recipe, meta: Row, front: Bool?, mirror: Bool?) throws {
        let requested = inputs["crop"] as? Row
        if let n = Self.number(crop["cropCoefficient"] ?? requested?["cropCoefficientOverride"]) {
            guard n > 0 else { throw CameraArchive.Problem.invalidRecord }
            style.rawZoom = n
        }
        if let ratio = Self.number(
            crop["targetLongSideToShortSideRatio"] ?? capture["targetLongSideToShortSideRatioOverride"]), ratio > 0
        {
            let aspect = max(ratio, 1 / ratio)
            if let framing = Crop.allCases.first(where: { abs(($0.ratio ?? 0) - aspect) < 0.012 }) {
                style.crop = framing
            }
        }
        let rotation: UInt32?
        if legacy {
            let value = Self.number(meta["orientation"])
            rotation = NegativeGeometry.legacyOrientation(value.flatMap { Int(exactly: $0) })
        } else {
            rotation = NegativeGeometry.pipelineOrientation(raw["orientation"])
        }
        let horizontal = Self.flag(crop["flipsHorizontally"])
        let vertical = Self.flag(crop["flipsVertically"]) == true
        let selfie = front == true && mirror == true
        if rotation != nil || horizontal != nil || vertical || selfie {
            style.negativeGeometry = NegativeGeometry(
                orientation: rotation, flipHorizontal: horizontal, flipVertical: vertical, mirrorFront: selfie)
        }

        if let base = Self.layer("baseDevelop", in: adjustments) {
            func tune(_ field: DevelopControl, _ name: String) {
                guard let n = Self.number(base[name]), (-100...100).contains(n) else { return }
                field.set(Int(n.rounded()), in: &style)
            }
            tune(.contrast, "contrastAmount")
            tune(.temperature, "temperatureAmount")
            tune(.tint, "tintAmount")
            tune(.vibrance, "vibranceAmount")
            if let n = Self.number(base["naturalHighlightAmount"]), (-1...1).contains(n) {
                style.highlights = n * 0.9
            }
            if let n = Self.number(base["shadowAmount"]), (-1...1).contains(n) {
                style.shadows = n * (n < 0 ? 0.6 : 0.9)
            }
        }
        if let n = Self.number(raw["exposure"]), (-2...2).contains(n) { style.ev = n }
        if let layer = Self.layer("sharpen", in: special) {
            if let n = Self.number(layer["amount"]), (0...1).contains(n) {
                style.sharpness = n
            } else if layer.isEmpty {
                style.sharpness = 0
            }
        }
        if let layer = Self.layer("shadowGrain", in: special), let n = Self.number(layer["opacity"]),
            (0...2).contains(n)
        {
            style.shadowGrain = n
        }
        if Self.flag(inputs["shadowGrainIsEnabled"]) == false
            || Self.layer("shadowGrain", in: special)?.isEmpty == true
        {
            style.shadowGrain = 0
        }
        if let halo = Self.layer("halation", in: special) {
            if halo.isEmpty {
                style.halation = 0
            } else if let stored = FilmHalation(archive: halo) {
                style.halation = stored.gradeLevel
                style.savedHalation = stored
            }
        }
        if let hdf = Self.layer("hdf", in: special) {
            style.savedDiffusion = HighlightDiffusion(archive: hdf)
            if let value = TextureGrades.diffusion.read(hdf["amount"]) {
                style.diffusion = value
            } else if hdf.isEmpty {
                style.diffusion = 0
            }
        }
        if let layer = Self.layer("blackMist", in: special) {
            if layer.isEmpty {
                style.mist = 0
            } else if let level = TextureGrades.mist.read(layer) {
                style.mist = level
            } else if let amount = Self.number(layer["microAmount"]) {
                style.mist =
                    TextureGrades.mist.levels.first(where: { abs(MistResponse($0).micro - amount) < 0.00001 })
                    ?? style.mist
            }
        }
        if let beta = Self.layer("halationBeta", in: special) {
            if let full = EdgeHalation(archive: beta) {
                style.savedEdgeHalation = full
            } else if style.filmID == "G1.250D",
                let amount = beta.isEmpty ? 0 : TextureGrades.halation.read(beta["amount"])
            {
                var layer = EdgeHalation.g1
                layer.amount = amount
                style.savedEdgeHalation = layer
            }
        }
        let dateInput = inputs["datePrint"] as? Row ?? [:]
        let stamp = Self.layer("datePrint", in: borders)
        let before = Self.layer("preLUTDatePrint", in: borders)
        let placement = [stamp, before].compactMap { $0 }.first { !$0.isEmpty }
        let hasLayer = stamp != nil || before != nil
        if hasLayer && placement == nil || (!hasLayer && Self.flag(dateInput["isEnabled"]) == false) {
            style.dateStamp = false; style.dateID = nil; style.imprintLayout = nil
        } else {
            let format =
                placement?["format"] ?? placement?["styleID"] ?? dateInput["selectedFormat"]
                ?? dateInput["selectedStyleID"]
            if let code = (format as? String)?.uppercased(),
                let id = style.camera.imprints.first(where: { code == $0 || code.hasSuffix("_" + $0) })
            {
                style.dateID = id; style.dateStamp = true
            }
            if let year = Self.number(placement?["yearOverride"] ?? dateInput["yearOverride"]),
                let exact = Int(exactly: year), (1970...9999).contains(exact)
            {
                style.dateYear = exact
            }
            let box =
                placement?["resolvedRenderPlacement"] ?? placement?["renderPlacementOverride"]
                ?? dateInput["renderPlacementOverride"]
            if let id = style.dateID, let spec = box as? Row, let coords = spec["normalizedRect"],
                let rect = CameraArchive.dateBox(coords)
            {
                style.imprintLayout = ImprintLayout(
                    type: id, box: rect, rotated: Self.flag(spec["isRotated"]) == true)
            }
        }
        let requestedBorder = inputs["border"] as? Row
        let frame = Self.layer("border", in: borders)
        if frame?.isEmpty == true {
            style.border = false; style.borderID = nil
        } else if let key = (frame?["borderName"] ?? frame?["type"] ?? requestedBorder?["selectedType"]) as? String
        {
            let id = style.camera.frames.first { $0.caseInsensitiveCompare(key) == .orderedSame }
            if id != nil || ["off", "none", ""].contains(key.lowercased()) {
                style.border = id != nil; style.borderID = id
            }
        }
    }
}
