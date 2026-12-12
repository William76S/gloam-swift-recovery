import Foundation

// The input files are complete before the request becomes visible. A committed
// record and its recovery request share the same UUID, including after a restart.
struct MaxCapture: Codable, Sendable {
    let id: UUID
    let date: Date
    let style: Recipe
    let quality: Double
    let metadata: PhotoMetadata?
    let keepOriginal: Bool
    let proRAW: Bool
    var attempted = false
    var directoryName: String { ".max-" + id.uuidString }

    func stage(at root: URL, photo: Data, raw: Data) throws -> URL {
        let manager = FileManager.default
        let url = root.appendingPathComponent(directoryName, isDirectory: true)
        let stage = root.appendingPathComponent(".input-" + id.uuidString, isDirectory: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stage) }
        try raw.write(to: stage.appendingPathComponent("Source.dng"))
        try photo.write(to: stage.appendingPathComponent("Source.jpg"))
        try JSONEncoder().encode(self).write(to: stage.appendingPathComponent("Capture.json"))
        try manager.moveItem(at: stage, to: url)
        return url
    }
}

public struct RecoveryReport: Sendable {
    public fileprivate(set) var recovered = 0
    public fileprivate(set) var pending = 0
}

extension PhotoRoll {
    public func save(
        photo: Data, recipe: Recipe, date: Date = Date(), keepOriginal: Bool = true,
        firstFrame: Data? = nil, raw: Data? = nil, quality: Double = PhotoRoll.captureJPEGQuality,
        isMax: Bool = false,
        imported: Bool = false, metadata: PhotoMetadata? = nil, appleProRAW: Bool = false
    ) throws -> Shot {
        let id = UUID()
        var pending: URL?
        if isMax, let raw, firstFrame == nil, !imported {
            let record = MaxCapture(
                id: id, date: date, style: recipe, quality: quality, metadata: metadata, keepOriginal: keepOriginal,
                proRAW: appleProRAW)
            pending = try record.stage(at: root, photo: photo, raw: raw)
        }
        let result = try developPhoto(
            id: id, photo: photo, recipe: recipe, date: date, keepOriginal: keepOriginal, firstFrame: firstFrame,
            raw: raw, quality: quality, isMax: isMax, imported: imported, metadata: metadata,
            appleProRAW: appleProRAW,
            staged: pending)
        if let pending { try? FileManager.default.removeItem(at: pending) }
        return result
    }

    /// Recover to the local album. Never replay a Photos write, which may have
    /// completed even if a notification was lost when the app exited.
    public func recoverMax(manual: Bool = false) throws -> RecoveryReport {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return RecoveryReport() }
        let children = try manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        var report = RecoveryReport()
        for folder in children where folder.lastPathComponent.hasPrefix(".max-") {
            try Task.checkCancellation()
            do {
                let resource = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard resource.isDirectory == true, resource.isSymbolicLink != true else { continue }
                let file = folder.appendingPathComponent("Capture.json")
                var request = try JSONDecoder().decode(MaxCapture.self, from: Data(contentsOf: file))
                guard request.directoryName == folder.lastPathComponent,
                    Catalog.films.contains(where: { $0.id == request.style.filmID })
                else {
                    report.pending += 1; continue
                }
                let final = root.appendingPathComponent(request.id.uuidString)
                if manager.fileExists(atPath: final.path) {
                    let data = try Data(contentsOf: final.appendingPathComponent("Shot.json"))
                    let committed = try JSONDecoder().decode(Shot.self, from: data)
                    guard committed.id == request.id, manager.fileExists(atPath: output(committed).path) else {
                        report.pending += 1; continue
                    }
                    try manager.removeItem(at: folder)
                    continue
                }
                guard manual || !request.attempted else { report.pending += 1; continue }
                request.attempted = true
                try JSONEncoder().encode(request).write(to: file, options: .atomic)
                let raw = try Data(contentsOf: folder.appendingPathComponent("Source.dng"), options: .mappedIfSafe)
                let jpeg = try Data(contentsOf: folder.appendingPathComponent("Source.jpg"), options: .mappedIfSafe)
                let staging = root.appendingPathComponent(".pending-" + request.id.uuidString)
                if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
                _ = try developPhoto(
                    id: request.id, photo: jpeg, recipe: request.style, date: request.date,
                    keepOriginal: request.keepOriginal,
                    raw: raw, quality: request.quality, isMax: true, metadata: request.metadata,
                    appleProRAW: request.proRAW, staged: folder)
                report.recovered += 1
                try? manager.removeItem(at: folder)
            } catch {
                report.pending += 1
            }
        }
        return report
    }
}
