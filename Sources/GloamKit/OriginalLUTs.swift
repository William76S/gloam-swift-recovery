import CoreImage
import ImageIO
import Accelerate
import Foundation

/// Adapter for a compatible provider of the bundled LCUBE001 / LHALD001
/// formats. Returning nil indicates that this resource cannot be decoded.
public protocol OriginalLUTDecoding: Sendable {
    func decodeLUT(file: URL, resource: String) throws -> ColorCube?
}

/// Cache only successful decodes and complete combinations. When there is
/// no decoder and no standard export, preview never opens the sealed files.
final class OriginalLUTLibrary {
    private let root: URL
    private let decoder: (any OriginalLUTDecoding)?
    private let hasExports: Bool
    private let cache = NSCache<NSString, Box>()
    private final class Box: NSObject {
        let table: ColorCube
        init(_ table: ColorCube) { self.table = table }
    }

    init(root: URL, decoder: (any OriginalLUTDecoding)?) {
        self.root = root
        self.decoder = decoder
        self.hasExports = FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Matrix", isDirectory: true).path)
        cache.totalCostLimit = 20 * 1024 * 1024
        cache.countLimit = 32
    }
    var available: Bool { decoder != nil || hasExports }

    private func store(_ table: ColorCube, as name: NSString) {
        cache.setObject(Box(table), forKey: name, cost: table.rgba.count)
    }

    private func readExport(_ resource: LUTResource) throws -> ColorCube? {
        let file = root.appendingPathComponent(resource.name)
        let fm = FileManager.default
        if resource.isHald && fm.fileExists(atPath: file.path) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw CameraProblem.brokenCube }
            if image.width == 190 && image.height == 190 { return try ColorCube(packed33: image) }
            return try ColorCube(hald: image)
        }
        let stem = file.deletingPathExtension()
        for ext in ["cube", "CUBE"] {
            let url = stem.appendingPathExtension(ext)
            if fm.fileExists(atPath: url.path) { return try ColorCube(file: url) }
        }
        return nil
    }

    func table(_ resource: LUTResource) throws -> ColorCube? {
        guard available else { return nil }
        let key = resource.name as NSString
        if let hit = cache.object(forKey: key) { return hit.table }
        var value: ColorCube?
        if let decoder {
            let file = root.appendingPathComponent("Original", isDirectory: true).appendingPathComponent(
                resource.packagedName)
            if FileManager.default.fileExists(atPath: file.path) {
                value = try decoder.decodeLUT(file: file, resource: resource.name)
            }
        }
        if value == nil && hasExports { value = try readExport(resource) }
        guard let table = value else { return nil }
        guard (2...128).contains(table.dimension),
            table.rgba.count == table.dimension * table.dimension * table.dimension
                * MemoryLayout<SIMD4<Float>>.stride
        else { throw CameraProblem.brokenCube }
        store(table, as: key)
        return table
    }

    func mix(_ inputs: [LUTMix]) throws -> ColorCube? {
        guard available, let first = inputs.first else { return nil }
        if inputs.count == 1 { return try table(first.resource) }
        let key =
            inputs.map { $0.resource.name + "@" + String($0.weight.bitPattern) }.joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit.table }
        guard let anchor = try table(first.resource) else { return nil }
        let count = anchor.rgba.count / MemoryLayout<Float>.stride
        var out = [Float](repeating: 0, count: count)
        for item in inputs {
            guard let table = try table(item.resource), table.dimension == anchor.dimension else { return nil }
            var scale = Float(item.weight)
            table.rgba.withUnsafeBytes { bytes in
                out.withUnsafeMutableBufferPointer { buffer in
                    let rgb = bytes.bindMemory(to: Float.self)
                    vDSP_vsma(
                        rgb.baseAddress!, 1, &scale, buffer.baseAddress!, 1, buffer.baseAddress!, 1,
                        vDSP_Length(count))
                }
            }
        }
        let table = ColorCube(dimension: anchor.dimension, rgba: out.withUnsafeBytes { Data($0) })
        store(table, as: key)
        return table
    }
}

extension Recipe {
    var usesLUTProfiles: Bool { opticalModel == .pipeline && processingRevision == 7 }
    var lutProfile: LUTProfile? { LUTProfile.all[variant?.rawValue ?? filmID] }
    // Develop edits affect the renderer, not the light measured at capture.
    var lutTemperature: Double {
        if let input = balanceInput {
            let bias: Double = calibration == .seventeen && !usesU2V2 && !usesShutterLookup ? 441 : 0
            return input.kelvin - bias
        }
        return colorTemperature
    }
    var lutInputs: [LUTMix] {
        lutProfile?.inputs(
            sceneEV: balanceInput?.sceneEV ?? lutSceneEV ?? captureMeter?.sceneEV, kelvin: lutTemperature,
            flash: flashFired == true) ?? []
    }
    mutating func rememberLUTScene(_ metadata: PhotoMetadata?) {
        guard usesLUTProfiles else { return }
        lutSceneEV = RawMeter(metadata, flash: flashFired == true, proRAW: appleProRAW == true).sceneEV
    }
}

extension FilmRenderer {
    private func originalLayer(_ input: CIImage, recipe: Recipe, profile: LUTProfile) throws -> CIImage? {
        guard originalLUTs.available, let table = try originalLUTs.mix(recipe.lutInputs) else { return nil }
        var result = apply(table, to: input)
        if case .masked(_, let dark, let name) = profile.mode {
            guard let other = try originalLUTs.table(LUTResource(name: dark)), let mask = filmTexture(name) else {
                return nil
            }
            let aligned = stretch(
                input.extent.width < input.extent.height ? mask.oriented(.right) : mask, to: input.extent)
            result = result.applyingFilter(
                "CIBlendWithMask",
                parameters: ["inputMaskImage": aligned, "inputBackgroundImage": apply(other, to: input)])
        }
        if case .original(let name, let opacity) = profile.tool {
            guard let tool = try originalLUTs.table(LUTResource(name: name)) else { return nil }
            result = blend(apply(tool, to: result), over: result, amount: opacity)
        }
        return result
    }

    func filmLUT(_ input: CIImage, recipe: Recipe) throws -> CIImage {
        let film = recipe.film
        if !recipe.usesLUTProfiles || overrides.contains(film.id) {
            let prior = try colorLayer(input, film: film, warmth: recipe.temperature)
            return apply(try stockTable(film), to: prior)
        }
        let profile = recipe.lutProfile
        let original = try profile.flatMap { try originalLayer(input, recipe: recipe, profile: $0) }
        var result: CIImage
        if let original { result = original } else { result = apply(try stockTable(film), to: input) }
        // The standard colour tools operate on the main pass, including
        // when a per-film approximation supplies the missing primary table.
        if case .standard(let name) = profile?.tool {
            result = apply(try cube(name), to: result)
        } else if film.id == "U2.CP200" {
            result = apply(try cube("U2_Color_2"), to: result)
            let low = RawMeter.Curve([(3400, 1), (3800, 0.5), (4000, 0)]).value(at: recipe.lutTemperature)
            if low > 0 {
                result = blend(apply(try cube("U2C100V2_LowTempAdd"), to: result), over: result, amount: low)
            }
        }
        return result
    }
}
