import Foundation
import CoreImage

/// An editor draft owns one decoded source. Its preview and the edits are
/// transient until PhotoRoll.saveEdit publishes the new revision.
public struct PhotoUpgradeDraft: Sendable {
    public let source: Shot
    public let recipe: Recipe
    public let image: CGImage
    public let preview: EditPreview
}

public enum PhotoUpgradeError: LocalizedError {
    case camera, profile, generation
    public var errorDescription: String? {
        switch self {
        case .camera:
            return Resources.text("legacy-upgrade.unsupported-camera", "This camera can’t be updated.")
        case .profile:
            return Resources.text("legacy-upgrade.unsupported-profile", "This color profile can’t be updated.")
        case .generation:
            return Resources.text("legacy-upgrade.generation-failed", "Couldn’t update this photo. Try again.")
        }
    }
}

extension Shot {
    public var needsEffectUpgrade: Bool {
        guard editable else { return false }
        // Early reconstructions tagged all folder imports as legacy, including
        // documents which already contain a pipeline recipe.
        if let model = recipe.opticalModel { return model == .legacy }
        return legacyCapture == true && revision == nil
    }

    func upgradedRecipe() throws -> Recipe {
        guard needsEffectUpgrade else { throw PhotoUpgradeError.generation }
        let bodyID = recipe.filmID.split(separator: ".").first.map(String.init)
        guard let body = Catalog.cameras.first(where: { $0.id == bodyID }) else {
            throw PhotoUpgradeError.camera
        }
        guard body.films.contains(where: { $0.id == recipe.filmID }) else { throw PhotoUpgradeError.profile }
        guard recipe.rawZoom.map({ $0.isFinite && $0 > 0 }) ?? true else { throw PhotoUpgradeError.generation }
        var next = recipe
        // Retain capture-specific framing, adjustments, timestamp layout and
        // texture selections. Only defaults follow the replacement profile.
        let wasDefault = recipe.sharpness == (recipe.optics?.sharpen?.amount ?? 0)
        let relative = recipe.sharpness / recipe.maximumSharpness
        next.opticalModel = .pipeline
        next.processingRevision = nil
        next.adoptCaptureOptics()
        next.sharpness = wasDefault ? next.optics?.sharpen?.amount ?? 0 : min(1, max(0, relative))
        next.rawDevelopment = hasRaw
        next.appleProRAW = recipe.appleProRAW ?? isMax
        next.rememberLUTScene(metadata)
        if hasRaw { next.meterNegative(metadata) }
        return next
    }
}

extension PhotoRoll {
    public func prepareEffectUpgrade(_ source: Shot) async throws -> PhotoUpgradeDraft {
        try Task.checkCancellation()
        try verifyCurrent(source)
        var style = try source.upgradedRecipe()
        if source.hasRaw {
            style.readWhiteBalance(CIRAWFilter(imageURL: raw(source)), metadata: source.metadata)
        }
        let preview = EditPreview()
        let image: CGImage
        do {
            image = try await preview.render(
                url: editSource(source, recipe: style), recipe: style, date: source.date)
        } catch {
            try Task.checkCancellation()
            throw PhotoUpgradeError.generation
        }
        try Task.checkCancellation()
        // An edit, RAW removal or deletion can win the race while decoding.
        try verifyCurrent(source)
        return PhotoUpgradeDraft(source: source, recipe: style, image: image, preview: preview)
    }
}
