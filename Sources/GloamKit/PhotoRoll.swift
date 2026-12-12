import Foundation
import CoreImage

public struct Shot: Codable, Identifiable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case photo, movie, livePhoto }
    public let id: UUID
    public let date: Date
    public let recipe: Recipe
    public let kind: Kind
    public let hasOriginal: Bool
    public let hasRaw: Bool
    public var metadata: PhotoMetadata?
    public var isMax: Bool?
    public var revision: UUID?
    public var imported: Bool?
    public var heic: Bool?
    public var legacyCapture: Bool?
    public var movieDetails: MovieDetails?
    public var hasSourceMovie: Bool?
    var encoding: PhotoEncoding?
    public var editable: Bool { kind == .photo && (hasRaw || hasOriginal) }
    public var canSwitchCamera: Bool {
        editable && (hasRaw || imported == true) && isMax != true && recipe.halfFramePair != true
    }
    public var title: String { recipe.camera.name + "   " + recipe.film.name }
}

/// Files are written into a staging directory, then published as one complete shot.
public actor PhotoRoll {
    public nonisolated let root: URL
    private let fm = FileManager.default
    var thumbnailSide: CGFloat = 540
    public init(root: URL? = nil) {
        self.root =
            root
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "GloamRoll", isDirectory: true)
    }
    public nonisolated func folder(_ shot: Shot) -> URL {
        root.appendingPathComponent(shot.id.uuidString, isDirectory: true)
    }
    private nonisolated func renderFolder(_ shot: Shot) -> URL {
        guard let revision = shot.revision else { return folder(shot) }
        return folder(shot).appendingPathComponent(revision.uuidString, isDirectory: true)
    }
    public nonisolated func output(_ shot: Shot) -> URL {
        renderFolder(shot).appendingPathComponent(
            shot.kind == .movie
                ? "Video.mov" : (shot.isHEIC ? "Photo.heic" : "Photo.jpg"))
    }
    public nonisolated func preview(_ shot: Shot) -> URL {
        renderFolder(shot).appendingPathComponent("Preview.jpg")
    }
    public nonisolated func original(_ shot: Shot) -> URL {
        shot.hasOriginal ? folder(shot).appendingPathComponent("Original.image") : output(shot)
    }
    public nonisolated func raw(_ shot: Shot) -> URL { folder(shot).appendingPathComponent("Original.dng") }

    public func list() throws -> [Shot] {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let urls = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return urls.compactMap { url -> Shot? in
            guard let id = UUID(uuidString: url.lastPathComponent),
                let data = try? Data(contentsOf: url.appendingPathComponent("Shot.json")),
                let shot = try? JSONDecoder().decode(Shot.self, from: data),
                shot.id == id, fm.fileExists(atPath: output(shot).path)
            else { return nil }
            return shot
        }.sorted { $0.date > $1.date }
    }
    func store(_ shot: Shot, previewImage: CIImage, content: (URL) throws -> Void) throws -> Shot {
        let stage = root.appendingPathComponent(".pending-" + shot.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
        try savePreview(previewImage, at: stage.appendingPathComponent("Preview.jpg"))
        try content(stage)
        try JSONEncoder().encode(shot).write(to: stage.appendingPathComponent("Shot.json"))
        try fm.moveItem(at: stage, to: folder(shot))
        return shot
    }

    func developPhoto(
        id: UUID, photo: Data, recipe requested: Recipe, date: Date = Date(), keepOriginal: Bool = true,
        firstFrame: Data? = nil, raw: Data? = nil, quality: Double = PhotoRoll.captureJPEGQuality,
        isMax: Bool = false,
        imported: Bool = false, metadata: PhotoMetadata? = nil, appleProRAW: Bool = false, staged: URL? = nil
    ) throws -> Shot {
        let r = FilmRenderer.shared
        var info = metadata ?? PhotoMetadata(data: photo)
        var recipe = requested
        let importedRAW = imported && FilmRenderer.isRawImage(photo)
        let negative = importedRAW ? photo : raw
        if let negative, !importedRAW, recipe.usesMeter { info.fillMissingExposure(from: negative) }
        if recipe.calibration == nil, let model = info.model { recipe.calibration = DeviceCalibration.match(model) }
        recipe.appleProRAW = appleProRAW || isMax
        recipe.flashFired = info.flash.map { $0 & 1 == 1 } ?? requested.flashFired
        recipe.rememberLUTScene(info)
        let captured = imported ? info.captureDate ?? date : date
        let original: CIImage
        var pairOriginal: Data?
        if let firstFrame {
            let joined = try r.halfFrameSource(r.decode(firstFrame), r.decode(photo))
            if keepOriginal {
                let encoded = try r.jpeg(joined, quality: 0.99)
                pairOriginal = encoded
                original = try r.decode(encoded)
            } else {
                original = joined
            }
            recipe.halfFramePair = true
            recipe.crop = .full
            recipe.rawDevelopment = false
        } else if let negative {
            var rawRecipe = recipe
            rawRecipe.meterNegative(info)
            let decoder =
                negative.count > 8 ? CIRAWFilter(imageData: negative, identifierHint: "com.adobe.raw-image") : nil
            rawRecipe.readWhiteBalance(decoder, metadata: info)
            if let frame = try? r.rawSource(
                decoder, flash: rawRecipe.flashBalance, development: rawRecipe.negativeSettings)
            {
                original = frame
                recipe = rawRecipe
                recipe.rawDevelopment = true
            } else {
                if importedRAW { throw CameraProblem.rawUnavailable }
                original = try r.decode(photo)
                recipe.rawDevelopment = false
            }
        } else {
            original = try r.decode(photo)
            recipe.rawDevelopment = false
        }
        let developed = try r.process(original, recipe: recipe, date: captured)
        let encoding = PhotoEncoding(quality: quality)
        let result = try r.encodePhoto(
            developed, as: encoding, properties: info.properties(date: captured, recipe: recipe))
        let storeJPEG = keepOriginal && !importedRAW
        let shot = Shot(
            id: id, date: captured, recipe: recipe, kind: .photo, hasOriginal: storeJPEG,
            hasRaw: negative != nil, metadata: info,
            isMax: isMax, imported: imported, encoding: encoding)
        return try store(shot, previewImage: developed) { directory in
            try result.write(to: directory.appendingPathComponent("Photo.jpg"))
            if storeJPEG {
                let source = pairOriginal ?? photo
                try persist(
                    source, staged: staged?.appendingPathComponent("Source.jpg"),
                    at: directory.appendingPathComponent("Original.image"))
            }
            if let negative {
                try persist(
                    negative, staged: staged?.appendingPathComponent("Source.dng"),
                    at: directory.appendingPathComponent("Original.dng"))
            }
        }
    }

    private func persist(_ data: Data, staged: URL?, at target: URL) throws {
        if let staged, (try? fm.linkItem(at: staged, to: target)) != nil { return }
        try data.write(to: target)
    }
    public nonisolated func companion(_ shot: Shot) -> URL {
        folder(shot).appendingPathComponent("Live.mov")
    }
    public nonisolated func shareItems(_ shot: Shot) -> [URL] {
        shot.kind == .livePhoto ? [output(shot), companion(shot)] : [output(shot)]
    }
    func saveLive(photo: Data, movie: URL, identifier: String, recipe: Recipe, date: Date, keepOriginal: Bool)
        throws -> Shot
    {
        let renderer = FilmRenderer.shared
        let frame = try renderer.process(renderer.decode(photo), recipe: recipe, date: date)
        let shot = Shot(
            id: UUID(), date: date, recipe: recipe, kind: .livePhoto, hasOriginal: keepOriginal, hasRaw: false)
        return try store(shot, previewImage: frame) { directory in
            try LivePair.writeStill(
                renderer.cgImage(frame), to: directory.appendingPathComponent("Photo.jpg"), identifier: identifier)
            try fm.copyItem(at: movie, to: directory.appendingPathComponent("Live.mov"))
            if keepOriginal { try photo.write(to: directory.appendingPathComponent("Original.image")) }
        }
    }
    public nonisolated func editSource(_ shot: Shot, recipe: Recipe) -> URL {
        if shot.hasRaw && (!shot.hasOriginal || recipe.rawDevelopment == true) { return raw(shot) }
        return original(shot)
    }

    /// The manifest is the commit point. A failed render or cancelled update leaves the previous revision visible.
    func verifyCurrent(_ source: Shot) throws {
        let data = try Data(contentsOf: folder(source).appendingPathComponent("Shot.json"))
        guard try JSONDecoder().decode(Shot.self, from: data) == source else { throw CameraProblem.failedToSave }
    }
    public func removeRaw(from source: Shot) throws -> Shot {
        try verifyCurrent(source)
        guard source.hasRaw else { return source }
        var recipe = source.recipe
        recipe.rawDevelopment = false
        let replacement = Shot(
            id: source.id, date: source.date, recipe: recipe, kind: source.kind, hasOriginal: source.hasOriginal,
            hasRaw: false, metadata: source.metadata, isMax: source.isMax, revision: source.revision,
            imported: source.imported, heic: source.heic, legacyCapture: source.legacyCapture,
            encoding: source.encoding)
        let manifest = folder(source).appendingPathComponent("Shot.json")
        let previous = try Data(contentsOf: manifest)
        try JSONEncoder().encode(replacement).write(to: manifest, options: .atomic)
        do { try fm.removeItem(at: raw(source)) } catch {
            try previous.write(to: manifest, options: .atomic); throw error
        }
        return replacement
    }

    public func saveEdit(of source: Shot, recipe input: Recipe, quality: Double? = nil) throws -> Shot {
        guard source.editable else { throw CameraProblem.cannotDecode }
        try verifyCurrent(source)
        if input.camera.id != source.recipe.camera.id && !source.canSwitchCamera {
            throw CameraProblem.incompatibleCamera
        }
        try Task.checkCancellation()
        var recipe = input
        let useRaw = source.hasRaw && (!source.hasOriginal || recipe.rawDevelopment == true)
        recipe.flashFired = source.recipe.flashFired
        recipe.rawZoom = source.recipe.rawZoom
        recipe.negativeGeometry = source.recipe.negativeGeometry
        recipe.halfFramePair = source.recipe.halfFramePair
        recipe.rawDevelopment = useRaw
        recipe.appleProRAW = source.recipe.appleProRAW ?? source.isMax
        recipe.calibration = source.recipe.calibration
        recipe.balanceInput = source.recipe.balanceInput ?? input.balanceInput
        recipe.lutSceneEV = source.recipe.lutSceneEV ?? input.lutSceneEV
        let base = editSource(source, recipe: recipe)
        let renderer = FilmRenderer.shared
        let frame = try renderer.developSource(
            base, flash: recipe.flashBalance, geometry: recipe.negativeGeometry, recipe: recipe)
        try Task.checkCancellation()
        let rendered = try renderer.process(frame, recipe: recipe, date: source.date)
        let encoding = PhotoEncoding(heic: source.isHEIC, quality: quality ?? source.encoding?.quality)
        let result = try renderer.encodePhoto(
            rendered, as: encoding,
            properties: source.metadata?.properties(date: source.date, recipe: recipe) ?? [:])
        try Task.checkCancellation()
        let shot = Shot(
            id: source.id, date: source.date, recipe: recipe, kind: .photo, hasOriginal: source.hasOriginal,
            hasRaw: source.hasRaw, metadata: source.metadata, isMax: source.isMax, revision: UUID(),
            imported: source.imported, heic: source.heic,
            legacyCapture: recipe.opticalModel == .pipeline && source.legacyCapture == true
                ? false : source.legacyCapture, encoding: encoding)
        let next = renderFolder(shot)
        try fm.createDirectory(at: next, withIntermediateDirectories: false)
        do {
            try result.write(to: output(shot))
            try savePreview(rendered, at: preview(shot))
            try Task.checkCancellation()
            try verifyCurrent(source)
            try JSONEncoder().encode(shot).write(
                to: folder(shot).appendingPathComponent("Shot.json"), options: .atomic)
        } catch {
            try? fm.removeItem(at: next)
            throw error
        }
        if source.revision != nil { try? fm.removeItem(at: renderFolder(source)) }
        return shot
    }

    public nonisolated func sourceMovie(_ shot: Shot) -> URL {
        folder(shot).appendingPathComponent("Source.mov")
    }
    public func save(
        movie: URL, thumbnail: CIImage, recipe: Recipe, date: Date = Date(), source: URL? = nil,
        details: MovieDetails? = nil
    ) throws -> Shot {
        let shot = Shot(
            id: UUID(), date: date, recipe: recipe, kind: .movie, hasOriginal: false, hasRaw: false,
            movieDetails: details, hasSourceMovie: source != nil)
        return try store(shot, previewImage: thumbnail) { directory in
            try fm.copyItem(at: movie, to: directory.appendingPathComponent("Video.mov"))
            if let source { try fm.copyItem(at: source, to: directory.appendingPathComponent("Source.mov")) }
        }
    }

    public func remove(_ shot: Shot) throws {
        let url = folder(shot)
        let record = try JSONDecoder().decode(
            Shot.self, from: Data(contentsOf: url.appendingPathComponent("Shot.json")))
        guard record.id == shot.id else { throw CameraProblem.failedToSave }
        try fm.removeItem(at: url)
    }
}
