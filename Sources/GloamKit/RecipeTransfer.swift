import Foundation

/// Snapshot of the checked controls in the editor. It never changes the camera session.
public struct RecipeTransfer: Sendable, Equatable {
    public enum Group: String, CaseIterable, Identifiable, Sendable {
        case tone, color, advanced
        public var id: String { rawValue }
        public var fields: [Field] {
            switch self {
            case .tone: return [.exposure, .highlights, .shadows, .contrast, .blackPoint, .whitePoint]
            case .color: return [.profile, .vibrance, .temperature, .tint, .negative]
            case .advanced: return [.border, .mist, .halation, .diffusion, .shadowGrain, .sharpness]
            }
        }
    }

    public enum Field: String, CaseIterable, Hashable, Sendable, Identifiable {
        case exposure, highlights, shadows, contrast, blackPoint, whitePoint, profile
        case negative, temperature, tint, vibrance
        case border, mist, halation, diffusion, shadowGrain, sharpness
        public var id: String { rawValue }
    }

    public let source: Recipe
    public let selection: Set<Field>

    public init(_ source: Recipe, selecting fields: Set<Field>) {
        self.source = source
        selection = fields
    }

    /// Only mark a known legacy/pipeline mismatch. Archives from older
    /// reconstruction builds did not identify the original pipeline.
    public func usesDifferentPipeline(than target: Recipe) -> Bool {
        guard let lhs = source.opticalModel, let rhs = target.opticalModel else { return false }
        return lhs != rhs
    }

    public func apply(to target: Recipe) throws -> Recipe {
        guard !selection.isEmpty, source.camera.id == target.camera.id else {
            throw CameraProblem.incompatibleCamera
        }
        guard !usesDifferentPipeline(than: target) else { throw CameraProblem.incompatiblePipeline }
        var result = target
        if selection.contains(.profile) {
            if result.filmID == source.filmID && result.archiveVariant != source.archiveVariant {
                result.savedFilmTone = nil
                result.savedShoulder = nil
                result.savedHalation = nil
                result.savedEdgeHalation = nil
                result.savedDiffusion = nil
                result.savedRaw?.scaleFactor = nil
            }
            result.filmID = source.filmID
            result.archiveVariant = source.archiveVariant
            if let meter = result.captureMeter { result.applyMeter(meter) }
            result.sharpness = target.sharpness
        }
        for field in selection {
            switch field {
            case .exposure: result.ev = source.effectiveExposure; result.captureMeter = nil
            case .highlights: result.highlights = source.highlights
            case .shadows: result.shadows = source.shadows
            case .contrast: result.contrast = source.contrast
            case .blackPoint: result.blackPoint = source.blackPoint
            case .whitePoint: result.whitePoint = source.whitePoint
            case .profile: break
            case .negative: result.negativeExposure = source.negativeExposure
            case .temperature: result.editTemperature(source.displayedTemperature)
            case .tint: result.editTint(source.displayedTint)
            case .vibrance: result.vibrance = source.vibrance
            case .border: result.border = source.border; result.borderID = source.borderID
            case .mist: result.mist = source.mist; result.mistQuality = source.mistQuality
            case .halation:
                result.halation = source.halation
                result.savedHalation = source.savedHalation
                result.savedEdgeHalation = source.savedEdgeHalation
            case .diffusion:
                result.diffusion = source.diffusion
                result.savedDiffusion = source.savedDiffusion
            case .shadowGrain: result.shadowGrain = source.shadowGrain
            case .sharpness: result.sharpness = source.sharpness / source.maximumSharpness * target.maximumSharpness
            }
        }
        return result
    }
}

public enum BatchOperation: Sendable {
    public enum Skip: Hashable, Sendable {
        case differentCamera, differentPipeline, noRaw, maxCapture, unsupported, unchanged
    }
    public func skipReason(for shot: Shot) -> Skip? {
        guard shot.kind == .photo else { return .unsupported }
        switch self {
        case .transfer(let transfer):
            if shot.recipe.camera.id != transfer.source.camera.id { return .differentCamera }
            if transfer.usesDifferentPipeline(than: shot.recipe) { return .differentPipeline }
            if !shot.hasOriginal && !shot.hasRaw { return .noRaw }
            if (try? transfer.apply(to: shot.recipe)) == shot.recipe { return .unchanged }
        case .camera(let camera):
            if shot.isMax == true { return .maxCapture }
            if !shot.hasRaw { return .noRaw }
            if camera.id == shot.recipe.camera.id { return .unchanged }
            if camera.id == "HF20" || shot.recipe.halfFramePair == true { return .unsupported }
        }
        return nil
    }

    case transfer(RecipeTransfer)
    case camera(CameraStyle)

    public func proposed(for shot: Shot) -> Recipe? {
        guard skipReason(for: shot) == nil else { return nil }
        var style = shot.recipe
        switch self {
        case .transfer(let transfer):
            guard let update = try? transfer.apply(to: style) else { return nil }
            style = update
        case .camera(let camera):
            style = .switching(shot, to: camera)
        }
        return style == shot.recipe ? nil : style
    }
}

public extension Recipe {
    /// Single and batch switches use the same capture facts. A manual
    /// exposure from one camera is not a default for another camera.
    static func switching(_ shot: Shot, to camera: CameraStyle) -> Self {
        var style = Recipe.initial(for: camera)
        style.flashFired = shot.recipe.flashFired
        style.rawZoom = shot.recipe.rawZoom
        style.negativeGeometry = shot.recipe.negativeGeometry
        style.calibration = shot.recipe.calibration
        style.appleProRAW = shot.recipe.appleProRAW ?? shot.isMax
        style.rawDevelopment = shot.hasRaw
        style.balanceInput = shot.recipe.balanceInput
        style.rememberLUTScene(shot.metadata)
        if shot.hasRaw { style.meterNegative(shot.metadata) }
        return style
    }
    static func editing(_ shot: Shot) -> Self {
        if shot.hasOriginal || shot.hasRaw { return shot.recipe }
        // A flattened photo already contains its look. Start with a literal pass through.
        var neutral = Recipe(film: shot.recipe.film)
        neutral.strength = 0
        neutral.vignette = 0
        neutral.grain = 0
        neutral.useCCDNoise = false
        neutral.retroVideo = false
        return neutral
    }
}

/// A batch operates on the original ordered selection, even if editing earlier
/// items changes the current album filter or thumbnail list.
public struct BatchSelection: Sendable {
    public let cameraID: String?
    public let eligible: [Shot]
    public let skipped: [BatchOperation.Skip: Int]
    public init(_ items: [Shot], operation: BatchOperation) throws {
        if case .camera(let camera) = operation { cameraID = camera.id } else { cameraID = nil }
        var keep = [Shot]()
        var counts = [BatchOperation.Skip: Int]()
        for shot in items {
            try Task.checkCancellation()
            if let reason = operation.skipReason(for: shot) {
                counts[reason, default: 0] += 1
            } else {
                keep.append(shot)
            }
        }
        eligible = keep
        skipped = counts
    }
}
