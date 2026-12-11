import Foundation
import CoreImage

/// A photo keeps the same pieces when the editor is reopened. Avoid Swift's
/// randomized hash seed so decoding an old recipe is stable across processes.
struct PrintVariant {
    private let seed: UInt64
    init(_ date: Date?) {
        seed = UInt64(bitPattern: Int64(((date?.timeIntervalSince1970 ?? 0) * 1000).rounded()))
    }
    func pick(_ lane: UInt64, _ choices: [Int]) -> Int {
        guard seed != 0 else { return choices[0] }
        var x = seed &+ (lane &* 0x9E3779B97F4A7C15)
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        return choices[Int((x ^ (x >> 31)) % UInt64(choices.count))]
    }
}

extension FilmRenderer {
    /// Two portrait 3:4 negatives make one 3:2 sheet. No divider is baked
    /// into the original. Each exposure keeps its own optical center.
    func halfFrameSource(_ left: CIImage, _ right: CIImage) throws -> CIImage {
        let w = floor(
            min(left.extent.width, right.extent.width, min(left.extent.height, right.extent.height) * 0.75))
        let h = floor(w * 4 / 3)
        guard w >= 2, h >= 2 else { throw CameraProblem.cannotDecode }
        func half(_ item: CIImage, _ offset: CGFloat) -> CIImage {
            let bounds = item.extent
            let x = floor(bounds.midX - w / 2), y = floor(bounds.midY - h / 2)
            return item.cropped(to: CGRect(x: x, y: y, width: w, height: h)).transformed(
                by: .init(translationX: offset - x, y: -y))
        }
        return half(left, 0).composited(over: half(right, w))
    }

    func developPair(_ original: CIImage, style: Recipe, date: Date?, preview: Bool) throws -> CIImage {
        let rect = original.extent
        let w = floor(rect.width / 2), h = rect.height
        guard w > 0, h > 0 else { throw CameraProblem.cannotRender }
        var cell = style
        cell.halfFramePair = false; cell.border = false; cell.dateStamp = false; cell.crop = .full
        let lens = lensTexture(cell.camera.id)
        func develop(_ index: Int) throws -> CIImage {
            let x = CGFloat(index) * w
            let bounds = CGRect(x: rect.minX + x, y: rect.minY, width: w, height: h)
            let raw = original.cropped(to: bounds)
            let exposure = date?.addingTimeInterval(Double(index))
            return try developFrame(raw, recipe: cell, date: exposure, preview: preview, time: 0, lens: lens)
                .transformed(by: .init(translationX: x, y: 0))
        }
        var result = try develop(0).composited(over: develop(1))
        let output = CGRect(x: 0, y: 0, width: 2 * w, height: h)
        let pieces = PrintVariant(date)
        func apply(_ name: String, _ frame: CGRect, flip: Bool = false) {
            guard let texture = filmTexture("Borders/GHALFCollage/" + name + ".png") else { return }
            let part = flip ? texture.oriented(.upMirrored) : texture
            result = stretch(part, to: frame).composited(over: result).cropped(to: output)
        }
        let middle = pieces.pick(1, [26, 30])
        let seam = max(2, round(h * 117 / 2848))
        apply("Middle/M1_\(middle)_\(middle)", CGRect(x: round(w - seam * 0.5), y: 0, width: seam, height: h))
        if style.border {
            let sides = ["25_3", "25_4", "28_6", "35_5", "36_2", "39_1"]
            for i in 0...1 {
                let name = "Outer/LR/A_LR_" + sides[pieces.pick(UInt64(i + 2), Array(sides.indices))]
                guard let side = filmTexture("Borders/GHALFCollage/" + name + ".png") else { continue }
                let thickness = max(1, round(h * side.extent.width / side.extent.height))
                apply(
                    name, CGRect(x: i == 0 ? 0 : 2 * w - thickness, y: 0, width: thickness, height: h), flip: i == 1
                )
            }
            if let strip = filmTexture("Borders/GHALFCollage/Outer/TB/A_V_24_1.png") {
                let stripHeight = max(1, round(h * strip.extent.height / 2814))
                let stripWidth = max(2 * w, round(h * strip.extent.width / 2814))
                let upper = stretch(
                    strip, to: CGRect(x: 0, y: h - stripHeight, width: stripWidth, height: stripHeight))
                let lower = stretch(
                    strip.oriented(.downMirrored), to: CGRect(x: 0, y: 0, width: stripWidth, height: stripHeight))
                result = upper.composited(over: lower.composited(over: result)).cropped(to: output)
            }
            if style.borderID == "135_Border_A" {
                let margin = max(1, round(h * 0.017))
                let paper = CIImage(color: .white).cropped(to: output)
                result = result.cropped(to: output.insetBy(dx: margin, dy: margin)).composited(over: paper)
            }
        }
        return result.cropped(to: output)
    }
}
