import Foundation

/// One selection is prepared at a time. A recipient can change or rename a
/// shared file without modifying the in-app photo or its original.
public final class ShareFiles: Sendable {
    public enum Format: Sendable { case processed, jpeg, raw, tiff, sourceVideo }
    public struct Item: Sendable {
        public let url: URL
        public let pairedVideo: URL?
    }
    public let items: [Item]
    private let directory: URL
    private init(items: [Item], directory: URL) {
        self.items = items
        self.directory = directory
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    public static func prepare(_ photos: [Shot], roll: PhotoRoll, format: Format) async throws -> ShareFiles {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(
            "Gloam-" + UUID().uuidString, isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var results = [Item]()
        try Task.checkCancellation()
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            for (index, shot) in photos.enumerated() {
                try Task.checkCancellation()
                let name =
                    "Gloam-" + shot.recipe.camera.id + "-" + formatter.string(from: shot.date)
                    + String(format: "-%03d", index + 1)
                let file = directory.appendingPathComponent(name)
                let source = roll.output(shot)
                let url: URL
                var pair: URL?
                switch format {
                case .sourceVideo:
                    guard shot.kind == .movie, shot.hasSourceMovie == true else { continue }
                    url = directory.appendingPathComponent(name + "-Source.mov")
                    try fm.copyItem(at: roll.sourceMovie(shot), to: url)
                case .raw:
                    guard shot.hasRaw else { continue }
                    url = file.appendingPathExtension("dng")
                    try fm.copyItem(at: roll.raw(shot), to: url)
                case .tiff:
                    guard shot.editable else { continue }
                    url = file.appendingPathExtension("tiff")
                    try autoreleasepool {
                        try FilmRenderer.shared.writeOriginalTIFF(
                            from: roll.editSource(shot, recipe: shot.recipe), to: url)
                    }
                case .jpeg where shot.kind != .movie && source.pathExtension.lowercased() != "jpg":
                    url = file.appendingPathExtension("jpg")
                    try autoreleasepool {
                        let renderer = FilmRenderer.shared
                        let frame = try renderer.developSource(source)
                        let props = shot.metadata?.properties(date: shot.date, recipe: shot.recipe) ?? [:]
                        try renderer.jpeg(frame, quality: 0.98, properties: props).write(to: url)
                    }
                case .processed, .jpeg:
                    url = file.appendingPathExtension(source.pathExtension)
                    try fm.copyItem(at: source, to: url)
                    if format == .processed && shot.kind == .livePhoto {
                        let companion = file.appendingPathExtension("mov")
                        try fm.copyItem(at: roll.companion(shot), to: companion)
                        pair = companion
                    }
                }
                results.append(Item(url: url, pairedVideo: pair))
            }
            try Task.checkCancellation()
            guard !results.isEmpty else { throw CameraProblem.missingResource }
            return ShareFiles(items: results, directory: directory)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }
}
