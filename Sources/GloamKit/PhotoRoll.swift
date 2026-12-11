import Foundation
import CoreImage

public struct Shot: Codable, Identifiable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case photo, movie }
    public let id: UUID
    public let date: Date
    public let recipe: Recipe
    public let kind: Kind
    public let hasOriginal: Bool
    public let hasRaw: Bool
    public var title: String { recipe.camera.name + "   " + recipe.film.name }
}

/// Files are written into a staging directory, then published as one complete shot.
public actor PhotoRoll {
    public nonisolated let root: URL
    private let fm = FileManager.default
    public init(root: URL? = nil) {
        self.root =
            root
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "GloamRoll", isDirectory: true)
    }
    public nonisolated func folder(_ shot: Shot) -> URL {
        root.appendingPathComponent(shot.id.uuidString, isDirectory: true)
    }
    public nonisolated func output(_ shot: Shot) -> URL {
        folder(shot).appendingPathComponent(shot.kind == .movie ? "Video.mov" : "Photo.jpg")
    }
    public nonisolated func preview(_ shot: Shot) -> URL { folder(shot).appendingPathComponent("Preview.jpg") }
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
    private func store(_ shot: Shot, previewImage: CIImage, content: (URL) throws -> Void) throws -> Shot {
        let stage = root.appendingPathComponent(".pending-" + shot.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
        let scale = min(1, 540 / max(previewImage.extent.width, previewImage.extent.height))
        let small = previewImage.transformed(by: .init(scaleX: scale, y: scale))
        try FilmRenderer.shared.jpeg(small, quality: 0.82).write(to: stage.appendingPathComponent("Preview.jpg"))
        try content(stage)
        try JSONEncoder().encode(shot).write(to: stage.appendingPathComponent("Shot.json"))
        try fm.moveItem(at: stage, to: folder(shot))
        return shot
    }

    public func save(
        photo: Data, recipe: Recipe, date: Date = Date(), keepOriginal: Bool = true,
        firstFrame: Data? = nil, raw: Data? = nil, quality: Double = 0.94
    ) throws -> Shot {
        let r = FilmRenderer.shared
        var original = try r.decode(photo)
        if let firstFrame { original = r.diptych(try r.decode(firstFrame), original) }
        let developed = try r.process(original, recipe: recipe, date: date)
        let result = try r.jpeg(developed, quality: quality)
        let shot = Shot(
            id: UUID(), date: date, recipe: recipe, kind: .photo, hasOriginal: keepOriginal, hasRaw: raw != nil)
        return try store(shot, previewImage: developed) { directory in
            try result.write(to: directory.appendingPathComponent("Photo.jpg"))
            if keepOriginal {
                let source = firstFrame == nil ? photo : try r.jpeg(original, quality: 0.99)
                try source.write(to: directory.appendingPathComponent("Original.image"))
            }
            if let raw { try raw.write(to: directory.appendingPathComponent("Original.dng")) }
        }
    }

    public func save(movie: URL, thumbnail: CIImage, recipe: Recipe, date: Date = Date()) throws -> Shot {
        let shot = Shot(id: UUID(), date: date, recipe: recipe, kind: .movie, hasOriginal: false, hasRaw: false)
        return try store(shot, previewImage: thumbnail) { directory in
            try fm.copyItem(at: movie, to: directory.appendingPathComponent("Video.mov"))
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
