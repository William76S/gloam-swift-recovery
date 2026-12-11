import Foundation
import CoreGraphics

/// Float RGBA in red-fastest order. Values describe a unit input domain in sRGB.
public struct ColorCube: Sendable {
    public let dimension: Int
    public let rgba: Data

    init(dimension: Int, rgba: Data) { self.dimension = dimension; self.rgba = rgba }
    public init(file: URL) throws {
        let raw = try Data(contentsOf: file, options: .mappedIfSafe)
        guard raw.count <= 40_000_000, let str = String(data: raw, encoding: .utf8) else {
            throw CameraProblem.brokenCube
        }
        try self.init(text: str)
    }

    public init(text: String) throws {
        var size = 0
        var out = [Float]()
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let keyword = fields.first else { continue }
            switch keyword {
            case "TITLE": continue
            case "LUT_3D_SIZE":
                guard size == 0, fields.count == 2, let n = Int(fields[1]), (2...128).contains(n) else {
                    throw CameraProblem.brokenCube
                }
                size = n
                out.reserveCapacity(n * n * n * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let endpoint: Float = keyword == "DOMAIN_MIN" ? 0 : 1
                guard fields.count == 4, fields.dropFirst().allSatisfy({ Float($0) == endpoint }) else {
                    throw CameraProblem.brokenCube
                }
            default:
                guard size > 0, fields.count == 3, out.count < size * size * size * 4 else {
                    throw CameraProblem.brokenCube
                }
                for f in fields {
                    guard let v = Float(f), v.isFinite else { throw CameraProblem.brokenCube }
                    out.append(v)
                }
                out.append(1)
            }
        }
        guard size > 0, out.count == size * size * size * 4 else { throw CameraProblem.brokenCube }
        dimension = size
        rgba = out.withUnsafeBytes { Data($0) }
    }

    /// Standard square Hald CLUT. Eight levels form a 512×512 image and a 64³ table.
    public init(hald: CGImage) throws {
        let w = hald.width
        let level = Int(cbrt(Double(w)).rounded())
        guard w == hald.height, (2...10).contains(level), level * level * level == w else {
            throw CameraProblem.brokenCube
        }
        var bytes = [UInt8](repeating: 0, count: w * w * 4)
        try bytes.withUnsafeMutableBytes { ptr in
            guard
                let ctx = CGContext(
                    data: ptr.baseAddress, width: w, height: w, bitsPerComponent: 8,
                    bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CameraProblem.brokenCube }
            ctx.draw(hald, in: CGRect(x: 0, y: 0, width: w, height: w))
        }
        guard stride(from: 3, to: bytes.count, by: 4).allSatisfy({ bytes[$0] == 255 }) else {
            throw CameraProblem.brokenCube
        }
        dimension = level * level
        rgba = bytes.map { Float($0) / 255 }.withUnsafeBytes { Data($0) }
    }
}
