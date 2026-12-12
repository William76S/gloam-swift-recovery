import Foundation
import ImageIO
import CoreImage
import CryptoKit
@preconcurrency import AVFoundation

/// Camera 1.x stores a directory per exposure. Some versions use the flat
/// filmParam document, others put the same fields in metadata.
public struct CameraArchive: Sendable {
    public enum Problem: Error { case unsupported, missingMedia, invalidRecord }
    public let recipe: Recipe
    public let date: Date?
    public let isMax: Bool
    public let favorite: Bool
    public let front: Bool?
    public let mirror: Bool?
    private typealias Record = [String: Any]
    public init(data: Data) throws {
        guard data.count <= 4_000_000, let root = try JSONSerialization.jsonObject(with: data) as? Record else {
            throw Problem.invalidRecord
        }
        let meta = root["metadata"] as? Record ?? root
        let param = meta["filmParam"] as? Record ?? root["filmParam"] as? Record ?? [:]
        let profile = meta["colorProfile"] as? Record ?? [:]
        let settings = param["cameraSettings"] as? Record ?? [:]
        let inputs = meta["runtimeInputs"] as? Record ?? [:]
        let pipeline = ArchiveEffects(root: root, meta: meta, inputs: inputs)
        func parse(_ value: Any?) -> String? {
            guard let text = value as? String, !text.isEmpty else { return nil }
            return Self.normalize(text)
        }
        let candidates: [Any?] = [
            meta["appCameraName"], root["appCameraName"], meta["appCameraCode"], param["cameraName"],
            settings["cameraName"], param["showImg"], param["code"], meta["cameraPresetID"], root["appCameraCode"],
        ]
        let cameras = Catalog.cameras.sorted { $0.id.count > $1.id.count }
        guard
            let body = candidates.compactMap(parse).compactMap({ value in
                cameras.first { cam in
                    let id = Self.normalize(cam.id)
                    return value == id || value == Self.normalize(cam.descriptionKey)
                        || value == Self.normalize(cam.artwork) || value.hasSuffix(id) || value.hasSuffix(id + "n")
                        || value == id + "camera" || (id == "ccd12" && value == "g12")
                }
            }).first
        else { throw Problem.unsupported }
        let codes: [Any?] = [
            meta["colorProfileID"], profile["id"], profile["code"], param["colorProfileCode"],
            param["selectedHF20ColorMode"], meta["colorProfileName"], profile["name"],
            param["selectedCubeFileName"], param["cubeFileName"], param["name"],
        ]
        var style = Recipe.initial(for: body)
        if pipeline.legacy {
            style.opticalModel = .legacy
            style.processingRevision = nil
            style.contrast = 1
            style.sharpness = 0
        }
        let keys = codes.compactMap { value -> String? in
            if let text = value as? String {
                let file = text as NSString
                if ["cube", "lcube", "hald", "lhald", "png"].contains(file.pathExtension.lowercased()) {
                    return parse((file.lastPathComponent as NSString).deletingPathExtension)
                }
            }
            return parse(value)
        }
        if let selected = Self.resolve(keys, in: body) {
            style.filmID = selected.id
            style.archiveVariant = FilmVariant.allCases.first {
                $0.filmID == selected.id && keys.contains(Self.normalize($0.rawValue))
            }
        } else if body.films.count > 1
            && [meta["colorProfileName"], meta["colorProfileID"], param["colorProfileCode"], profile["code"]]
                .compactMap(parse).isEmpty == false
        {
            throw Problem.unsupported
        }
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                return nil
            }
            return n.doubleValue
        }
        if let amount = number(meta["mergeFactor"] ?? inputs["mergeFactor"]), (0...1).contains(amount) {
            style.strength = amount
        }
        if let zoom = number(meta["zoomCoefficient"] ?? inputs["zoomCoefficient"]) {
            guard zoom > 0 else { throw Problem.invalidRecord }
            style.rawZoom = zoom
        }
        if let ratio = number(param["cameraWHRatio"] ?? settings["cameraWHRatio"]), ratio > 0 {
            let ratio = max(ratio, 1 / ratio)
            if let option = Crop.allCases.first(where: { abs(($0.ratio ?? 0) - ratio) < 0.012 }) {
                style.crop = option
            }
        }
        let extras = meta["captureExtras"] as? Record ?? [:]
        if let border = (meta["borderInstanceParams"] ?? extras["borderInstanceParams"]) as? Record,
            let id = (border["borderName"] ?? border["borderType"]) as? String,
            body.frames.contains(id)
        {
            style.border = true; style.borderID = id
        } else if let id = param["selectedBorderType"] as? String {
            let code = Self.normalize(id)
            style.borderID = body.frames.first {
                Self.normalize($0) == code
                    || ($0.components(separatedBy: "_Border_").last?.lowercased() == id.lowercased())
            }
            style.border = style.borderID != nil
        }
        if let year = number(param["selectedDatePrintYearOverride"]), (1970...9999).contains(year) {
            style.dateYear = Int(year)
        }
        let printInfo = (meta["datePrintInstanceParams"] ?? extras["datePrintInstanceParams"]) as? Record
        if let raw = (printInfo?["type"] ?? param["selectedDatePrintType"]) as? String {
            let code = raw.uppercased()
            let selection = body.imprints.first { code == $0 || code.hasSuffix("_" + $0) }
            style.dateID = selection
            style.dateStamp = selection != nil
            if let selection, let object = printInfo?["normalizedRect"], let box = Self.dateBox(object) {
                style.imprintLayout = ImprintLayout(
                    type: selection, box: box, rotated: printInfo?["isRotated"] as? Bool == true)
            }
        }
        if let data = (meta["leakageInfo"] ?? extras["leakageInfo"]) as? Record, data["isApplied"] as? Bool == true
        {
            style.leak = min(1, max(0, number(data["opacity"]) ?? 0.5))
        }
        if let dust = (meta["dustInfo"] ?? extras["dustInfo"]) as? Record {
            style.dust = dust["isDisplay"] as? Bool == true ? 0.6 : 0
        } else if let enabled = param["dustIsDisplay"] as? Bool {
            style.dust = enabled ? 0.6 : 0
        }
        let blackMist = meta["blackMistInstanceParams"] ?? extras["blackMistInstanceParams"]
        if let value = TextureGrades.mist.read(blackMist)
            ?? TextureGrades.mist.read(param["selectedBlackMistGrade"])
        {
            style.mist = value
            if let record = blackMist as? Record, let code = (record["qualityCode"] ?? record["quality"]) as? String
            {
                style.mistQuality = MistQuality(rawValue: code.lowercased())
            }
        }
        if let value = TextureGrades.diffusion.read(param["selectedHDFGrade"] ?? inputs["hdfGradeCode"]) {
            style.diffusion = value
        }
        if let value = TextureGrades.halation.read(param["selectedHalationGrade"] ?? inputs["halationGrade"]) {
            style.halation = value
        }
        if body.id == "CCD2008", let enabled = param["ccdNoiseIsDisplay"] as? Bool { style.useCCDNoise = enabled }
        if body.id == "FX" || body.id == "GRD" {
            func shift(_ key: String) -> Int? {
                guard let scalar = number(param[key]), (-6...6).contains(scalar), scalar.rounded() == scalar else {
                    return nil
                }
                return Int(scalar)
            }
            style.redShift = shift("currWBOffset")
            style.blueShift = shift("currTintOffset")
        }
        let mode = parse(pipeline.mode ?? meta["captureMode"])
        isMax = (settings["isMax"] as? Bool) == true || mode == "max" || mode == "appleproraw"
        style.appleProRAW = isMax || meta["legacyIsProRAW"] as? Bool == true
        favorite = (meta["isFavorite"] as? Bool) == true || root["isFavorite"] as? Bool == true
        front = ArchiveEffects.flag(meta["isUsingFrontCamera"] ?? extras["isUsingFrontCamera"])
        mirror = ArchiveEffects.flag(meta["mirrorFrontCamera"] ?? extras["mirrorFrontCamera"])
        let stampInputs = inputs["datePrint"] as? Record
        date = Self.date(meta["createdAt"] ?? root["createdAt"] ?? meta["timestamp"] ?? stampInputs?["captureDate"])
        try pipeline.apply(to: &style, meta: meta, front: front, mirror: mirror)
        recipe = style
    }

    static func dateBox(_ value: Any) -> CGRect? {
        if let map = value as? Record, let x = ArchiveEffects.number(map["minX"]),
            let y = ArchiveEffects.number(map["minY"]),
            let endX = ArchiveEffects.number(map["maxX"]), let endY = ArchiveEffects.number(map["maxY"]), endX > x,
            endY > y
        {
            return CGRect(x: x, y: y, width: endX - x, height: endY - y)
        }
        if let map = value as? Record, let x = map["x"] as? Double, let y = map["y"] as? Double,
            let w = map["width"] as? Double, let h = map["height"] as? Double
        {
            return CGRect(x: x, y: y, width: w, height: h)
        }
        if let numbers = value as? [Double], numbers.count == 4 {
            return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        }
        guard JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value)
        else { return nil }
        return try? JSONDecoder().decode(CGRect.self, from: data)
    }
    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    // The archive can come from a phone using a different language. Keep
    // only the profile labels after reading the nine translation tables.
    private static let namesByFilm: [String: Set<String>] = {
        let aliases: [String: [String]] = [
            "CCD2008.R51": ["std", "ccd2008std", "ccd2008r51"], "CCD2008.IP5": ["ip5"],
            "T3.5207E": ["t3k5207v3", "k5207", "T3_5207S2"], "T3.5219E": ["t3k5219", "k5219", "T3_5219"],
            "T3.400TX": ["tx400", "t3tx400v2", "T3_TX400"],
            "T3.5205E": ["t3k52052"], "T3.8552E": ["t38552", "T3FUJI8552"],
            "T3.EK100L": ["t3ek100v2", "T3_EK100", "T3_EK100LV3"],
            "U2.G200": ["gold200"], "U2.C100": ["u2c100v2", "U2_C1002"], "U2.U400": ["u2u400v2"],
            "U2.XT400": ["u2xtra400v2", "U2_XTRA400"],
            "GRD.MONO": ["nomo", "monochrome", "GRD_NOMO"], "GRD.HIBW": ["highcontrastbw", "grdhbw"],
            "GRD.STD": ["classic", "GRD_Std3"], "GRD.NEG": ["negative", "GRD_Neg2"],
            "GRD.POS": ["positive", "GRD_Pos2"],
            "CCD12.STD": ["classic", "default"], "CCD12.SKIN": ["natural", "nature"],
            "CCD12.BLUE": ["landscape", "vivid"], "HF20.STD": ["standard"], "HF20.CINEMA": ["cinemode"],
            "HF20.CINEMA2": ["cinemode2"],
            "FX.NCR": ["classicnegativer"],
            "FX.CC": ["classicchrome", "FX_CC2"], "FX.NC": ["classicnegative", "FX_Neg", "FX_Neg2", "FX_Neg3"],
            "FX.NN": ["nostalgicnegative", "FX_NN2"], "GHALF.250D": ["GHALF_5207"],
            "GHALF.500T": ["GHALF_500TO", "GHALF500TV2"],
            "GHALF.50D": ["GHALF_50DH"], "M72.250D": ["M72K250D2", "M72_250DV2"], "T3.PR400L": ["T3_PR400"],
            "GRD.POSR2": ["gr2positive", "GRD_PosR2"], "U2.CP200": ["U2CP200"],
        ]
        var index = [String: Set<String>]()
        for film in Catalog.films {
            let names =
                [
                    film.id, String(film.id.split(separator: ".").last ?? ""), film.artwork, film.name,
                    film.summaryKey,
                ] + (aliases[film.id] ?? [])
            index[film.id] = Set(names.map(normalize).filter { !$0.isEmpty })
        }
        for locale in Resources.locales {
            guard let labels = Resources.translations(locale) else { continue }
            for film in Catalog.films {
                if let title = labels[film.nameKey], !title.isEmpty {
                    index[film.id, default: []].insert(normalize(title))
                }
            }
        }
        return index
    }()
    private static func resolve(_ fields: [String], in camera: CameraStyle) -> Film? {
        // Exact codes and names must beat suffix matches. For example the
        // Korean GR II Positive name ends in the complete Positive label.
        for name in fields where !name.isEmpty {
            if let hit = camera.films.first(where: { namesByFilm[$0.id]?.contains(name) == true }) { return hit }
        }
        for name in fields where !name.isEmpty {
            var best: Film?
            var length = 3
            for film in camera.films {
                for token in namesByFilm[film.id] ?? [] where token.count > length && name.hasSuffix(token) {
                    best = film
                    length = token.count
                }
            }
            if let best { return best }
        }
        return nil
    }
    static func date(_ value: Any?) -> Date? {
        if let s = value as? String {
            let iso = ISO8601DateFormatter()
            if let date = iso.date(from: s) { return date }
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: s) { return date }
            if let seconds = Double(s) { return date(seconds) }
        }
        guard let n = (value as? NSNumber)?.doubleValue, n.isFinite, n > 0, n < 100_000_000_000_000 else {
            return nil
        }
        if n > 10_000_000_000 { return Date(timeIntervalSince1970: n / 1000) }
        if n > 1_300_000_000 { return Date(timeIntervalSince1970: n) }
        return Date(timeIntervalSinceReferenceDate: n)
    }
}

extension PhotoRoll {
    /// Returns only recognized capture folders. Never follows a path from the JSON.
    public func archiveFolders(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        let properties: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let direct = root.appendingPathComponent("meta.json")
        if manager.fileExists(atPath: direct.path) { return [root] }
        var found = [URL]()
        guard
            let walker = manager.enumerator(
                at: root, includingPropertiesForKeys: properties,
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw CameraArchive.Problem.missingMedia }
        while let child = walker.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try child.resourceValues(forKeys: Set(properties))
            if values.isSymbolicLink == true { walker.skipDescendants(); continue }
            if values.isDirectory == true,
                manager.fileExists(atPath: child.appendingPathComponent("meta.json").path)
            {
                found.append(child)
                walker.skipDescendants()
            }
        }
        return found.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func importCapture(_ directory: URL) async throws -> (shot: Shot, favorite: Bool)? {
        let manager = FileManager.default
        let children = try manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles)
        var files = [String: URL]()
        for item in children {
            let info = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            files[item.lastPathComponent.lowercased()] = item
        }
        guard let info = files["meta.json"],
            let metaSize = try info.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            metaSize > 0, metaSize <= 4_000_000
        else { throw CameraArchive.Problem.invalidRecord }
        let bytes = try Data(contentsOf: info)
        let legacy = try CameraArchive(data: bytes)
        let still = files["photo.jpg"] ?? files["photo.heic"]
        let movie = files["video.mov"]
        let live = files["live.mov"]
        guard let primary = still ?? movie else { throw CameraArchive.Problem.missingMedia }
        let kind: Shot.Kind = still == nil ? .movie : live == nil ? .photo : .livePhoto
        let raw = kind == .photo ? files["raw.dng"] ?? files["source.dng"] : nil
        let source = kind == .photo ? files["source.tiff"] : nil
        let heic = still?.pathExtension.lowercased() == "heic"
        var hasher = SHA256()
        hasher.update(data: bytes)
        let input = try FileHandle(forReadingFrom: primary)
        defer { try? input.close() }
        while let block = try input.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: block)
        }
        let id = hasher.finalize().withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        guard !manager.fileExists(atPath: root.appendingPathComponent(id.uuidString).path) else { return nil }
        let renderer = FilmRenderer.shared
        let preview: CIImage
        var tags: PhotoMetadata?
        if let still {
            let data = try Data(contentsOf: still, options: .mappedIfSafe)
            preview = try renderer.decode(data, maxSide: Int(thumbnailSide))
            tags = PhotoMetadata(
                data: data, zoom: legacy.recipe.rawZoom, front: legacy.front, mirrored: legacy.mirror)
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: primary))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailSide, height: thumbnailSide)
            let poster = try await generator.image(at: .zero)
            preview = CIImage(cgImage: poster.image)
        }
        let creation = try primary.resourceValues(forKeys: [.creationDateKey]).creationDate
        let date =
            legacy.date ?? tags?.captureDate ?? CameraArchive.date(directory.lastPathComponent) ?? creation
            ?? Date()
        var style = legacy.recipe
        if let raw, let data = try? Data(contentsOf: raw, options: .mappedIfSafe) {
            tags?.fillMissingExposure(from: data)
        }
        style.flashFired = tags?.flash.map { $0 & 1 == 1 }
        style.rawDevelopment = raw != nil
        style.rememberLUTScene(tags)
        if let model = tags?.model, style.calibration == nil { style.calibration = DeviceCalibration.match(model) }
        if let raw {
            style.meterNegative(tags)
            if style.usesWhiteBalanceProfiles { style.readWhiteBalance(CIRAWFilter(imageURL: raw), metadata: tags) }
        }
        let details: MovieDetails?
        if kind == .movie { details = try await MovieDetails.read(primary, range: .sdr) } else { details = nil }
        let shot = Shot(
            id: id, date: date, recipe: style, kind: kind, hasOriginal: source != nil, hasRaw: raw != nil,
            metadata: tags, isMax: legacy.isMax, imported: true, heic: heic,
            legacyCapture: style.opticalModel == .legacy,
            movieDetails: details, hasSourceMovie: kind == .movie && files["source.mov"] != nil)
        try Task.checkCancellation()
        let imported = try store(shot, previewImage: preview) { staging in
            try manager.copyItem(at: primary, to: staging.appendingPathComponent(output(shot).lastPathComponent))
            if let live, kind == .livePhoto {
                try manager.copyItem(at: live, to: staging.appendingPathComponent("Live.mov"))
            }
            if let raw { try manager.copyItem(at: raw, to: staging.appendingPathComponent("Original.dng")) }
            if let source { try manager.copyItem(at: source, to: staging.appendingPathComponent("Original.image")) }
            if let original = files["source.mov"], kind == .movie {
                try manager.copyItem(at: original, to: staging.appendingPathComponent("Source.mov"))
            }
            try Task.checkCancellation()
        }
        return (imported, legacy.favorite)
    }
}
