import Foundation
import CoreLocation
import Photos

/// This record is only created by a successful local export. IDs from an imported
/// album, clipboard or archive are never used to modify a Photos asset.
public struct ExportedAsset: Codable, Equatable, Sendable {
    public let photoID: UUID
    public let identifier: String
    public let revision: UUID?
    public init(photoID: UUID, identifier: String, revision: UUID?) {
        self.photoID = photoID
        self.identifier = identifier
        self.revision = revision
    }
}

extension PhotoRoll {
    private func linkURL(_ shot: Shot) -> URL { folder(shot).appendingPathComponent(".PhotosLink.json") }

    public func recordExport(_ shot: Shot, identifier: String) throws {
        guard !identifier.isEmpty else { throw CameraProblem.failedToSave }
        try verifyCurrent(shot)
        let link = ExportedAsset(photoID: shot.id, identifier: identifier, revision: shot.revision)
        try JSONEncoder().encode(link).write(to: linkURL(shot), options: .atomic)
    }
    public func pendingSync(_ shot: Shot) -> ExportedAsset? {
        guard shot.kind == .photo, shot.revision != nil,
            (try? verifyCurrent(shot)) != nil,
            let data = try? Data(contentsOf: linkURL(shot)),
            let link = try? JSONDecoder().decode(ExportedAsset.self, from: data),
            link.photoID == shot.id, !link.identifier.isEmpty, link.revision != shot.revision
        else { return nil }
        return link
    }
}

public enum PhotoDestination: Sendable {
    case album, library, limited, denied
    public static func resolve(readWrite: PHAuthorizationStatus, add: PHAuthorizationStatus) -> Self {
        if readWrite == .authorized { return .album }
        if readWrite == .limited { return .limited }
        if add == .authorized || add == .limited { return .library }
        return .denied
    }
}

public actor PhotoLibraryOutput {
    private let roll: PhotoRoll
    private var albumIdentifier: String?
    // A change block is synchronous, and its result is read only after Photos
    // has delivered the transaction's completion.
    private final class Receipt: @unchecked Sendable {
        var assetID: String?
        var albumID: String?
    }
    public init(roll: PhotoRoll) { self.roll = roll }
    public static func destination(requestReadAccess: Bool) async -> PhotoDestination {
        var read = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if requestReadAccess && read == .notDetermined {
            read = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        var add = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if read != .authorized && read != .limited && add == .notDetermined
            && (!requestReadAccess || read == .notDetermined)
        {
            add = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        return PhotoDestination.resolve(readWrite: read, add: add)
    }
    private var albumTitle: String {
        Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String ?? "Gloam"
    }
    private func album() -> PHAssetCollection? {
        if let albumIdentifier,
            let collection = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumIdentifier], options: nil
            ).firstObject
        {
            return collection
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumTitle)
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
            .firstObject
        albumIdentifier = result?.localIdentifier
        return result
    }
    public func export(_ shot: Shot, location: CLLocation?, to destination: PhotoDestination) async throws
        -> PhotoDestination
    {
        guard destination != .denied else { return .denied }
        let url = roll.output(shot)
        let pair = shot.kind == .livePhoto ? roll.companion(shot) : nil
        let collection = destination == .album ? album() : nil
        let title = albumTitle
        let receipt = Receipt()
        try await PHPhotoLibrary.shared().performChanges {
            let create = PHAssetCreationRequest.forAsset()
            create.creationDate = shot.date
            create.location = location
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = "Gloam-" + shot.id.uuidString + "." + url.pathExtension
            create.addResource(with: shot.kind == .movie ? .video : .photo, fileURL: url, options: options)
            if let pair { create.addResource(with: .pairedVideo, fileURL: pair, options: nil) }
            guard let placeholder = create.placeholderForCreatedAsset else { return }
            receipt.assetID = placeholder.localIdentifier
            guard destination == .album else { return }
            if let collection {
                guard collection.canPerform(.addContent), let edit = PHAssetCollectionChangeRequest(for: collection)
                else { return }
                edit.addAssets([placeholder] as NSArray)
                receipt.albumID = collection.localIdentifier
            } else {
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                album.addAssets([placeholder] as NSArray)
                receipt.albumID = album.placeholderForCreatedAssetCollection.localIdentifier
            }
        }
        guard let id = receipt.assetID else { throw CameraProblem.failedToSave }
        if let album = receipt.albumID { albumIdentifier = album }
        // The Photos transaction has committed. Never retry it because the app
        // was closed or the local record was deleted while the export ran.
        if destination == .album { try? await roll.recordExport(shot, identifier: id) }
        if destination == .album && receipt.albumID == nil { return .library }
        return destination
    }
    /// Do not prompt in the background, replace someone else's adjustments,
    /// or create another copy when the linked asset is no longer accessible.
    public func sync(_ shot: Shot) async throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
            let link = await roll.pendingSync(shot),
            let asset = PHAsset.fetchAssets(withLocalIdentifiers: [link.identifier], options: nil).firstObject,
            asset.mediaType == .image, asset.canPerform(.content)
        else { return }
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = false
        options.canHandleAdjustmentData = { _ in true }
        let input: PHContentEditingInput? = await withCheckedContinuation { done in
            asset.requestContentEditingInput(with: options) { input, _ in done.resume(returning: input) }
        }
        guard let input else { throw CameraProblem.cannotDecode }
        let owner = (Bundle.main.bundleIdentifier ?? "Gloam") + ".edit"
        if let prior = input.adjustmentData {
            guard prior.formatIdentifier == owner, prior.formatVersion == "1",
                let receipt = try? JSONDecoder().decode(ExportedAsset.self, from: prior.data), receipt == link
            else { return }
        }
        try Task.checkCancellation()
        guard link == (await roll.pendingSync(shot)) else { return }
        let output = PHContentEditingOutput(contentEditingInput: input)
        let current = ExportedAsset(photoID: shot.id, identifier: link.identifier, revision: shot.revision)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: owner, formatVersion: "1", data: try JSONEncoder().encode(current))
        if shot.isHEIC && !["heic", "heif"].contains(output.renderedContentURL.pathExtension.lowercased()) {
            try roll.writeJPEG(shot, to: output.renderedContentURL)
        } else {
            try FileManager.default.copyItem(at: roll.output(shot), to: output.renderedContentURL)
        }
        try Task.checkCancellation()
        guard link == (await roll.pendingSync(shot)) else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).contentEditingOutput = output
        }
        try await roll.recordExport(shot, identifier: link.identifier)
    }
}
