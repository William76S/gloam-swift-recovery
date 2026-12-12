import CoreImage
import Foundation

extension FilmRenderer {
    func imprint(_ date: Date, style: Recipe, on source: CIImage) -> CIImage {
        let camera = style.camera.id
        let format = style.dateID ?? "A"
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute], from: date)
        let year = style.dateYear ?? parts.year ?? 2000
        let y = String(format: "%02d", year % 100), m = String(format: "%02d", parts.month ?? 1)
        let d = String(format: "%02d", parts.day ?? 1)
        let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let path: String
        let text: String
        switch camera {
        case "CCD12":
            path = "DatePrint/CCD12/CCD12_"
            text = "\(year)/\(m)/\(d)" + (format == "A" ? " " + clock : "")
        case "U2":
            path = "DatePrint/U2/01_U2_Date_"
            text =
                format == "C"
                ? d + " " + clock : format == "B" ? m + " " + d + " '" + y : "'" + y + " " + m + " " + d
        default:
            path = "DatePrint/T3/01_T3_Date_"
            let month = String(parts.month ?? 1), day = String(parts.day ?? 1)
            text =
                format == "C"
                ? clock + " " + day
                : format == "B" ? month + " " + day + " " + String(year) : String(year) + " " + month + " " + day
        }
        let bounds = source.extent
        let side = min(bounds.width, bounds.height)
        let height = max(4, round(side * (camera == "CCD12" ? 0.025 : 0.035)))
        let inset = side * (style.border ? 0.108 : 0.048)
        var x = bounds.maxX - inset
        var ink: CIImage?
        for ch in text.reversed() {
            if ch == " " { x -= height * 0.62; continue }
            let names: [Character: String] = [
                ":": camera == "CCD12" ? "colon" : "Colon", "/": "oblique", "'": "Quotes",
            ]
            guard let char = filmTexture(path + (names[ch] ?? String(ch)) + ".png") else { continue }
            let w = round(height * char.extent.width / char.extent.height)
            x -= w
            let glyph = stretch(
                char, to: CGRect(x: floor(x), y: floor(bounds.minY + inset), width: w, height: height))
            if let prior = ink {
                ink = glyph.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": prior])
            } else {
                ink = glyph
            }
            x -= height * (camera == "T3" ? 0.04 : 0.06)
        }
        guard var mask = ink else { return source }
        if let layout = style.imprintLayout, layout.type == format {
            let r = layout.box
            let target = CGRect(
                x: bounds.minX + r.minX * bounds.width, y: bounds.maxY - r.maxY * bounds.height,
                width: r.width * bounds.width, height: r.height * bounds.height
            ).integral.intersection(bounds)
            if !target.isEmpty {
                if layout.rotated { mask = mask.oriented(.down) }
                mask = stretch(mask, to: target)
            }
        }
        return mask.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": source]).cropped(
            to: bounds)
    }
    func mount(_ input: CIImage, style: Recipe, date: Date?) -> CIImage {
        let pieces = PrintVariant(date)
        let id = style.borderID ?? "135_Border_A"
        let vertical = input.extent.height > input.extent.width
        let frame = vertical ? input.oriented(.right) : input
        let rect = frame.extent
        let bw = max(2, round(rect.height * 0.047))
        let paper = CIImage(color: .white).cropped(to: rect)
        let black = CIImage(color: .black).cropped(to: rect)
        var result = frame
        func edge(_ filename: String, _ whereTo: CGRect, light: Bool = false) {
            guard let resource = filmTexture("Borders/" + filename) else { return }
            let part = stretch(resource, to: whereTo)
            if light {
                result = part.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": result])
                    .cropped(to: rect)
            } else {
                result = part.composited(over: result).cropped(to: rect)
            }
        }
        func inset(_ size: CGFloat, background: CIImage) {
            let inner = rect.insetBy(dx: size, dy: size)
            if !inner.isEmpty { result = frame.cropped(to: inner).composited(over: background) }
        }
        switch id {
        case "135_Border_A":
            inset(bw, background: paper)
            if let art = filmTexture("Borders/135A/135A_Border_\(pieces.pick(1,[1,2])).png") {
                let width = max(2, round(rect.height * art.extent.width / art.extent.height))
                let part = stretch(art, to: CGRect(x: bw - 1, y: 0, width: width, height: rect.height))
                let strip = part.cropped(to: CGRect(x: bw - 1, y: 0, width: width / 2, height: rect.height))
                let mirrored = strip.oriented(.upMirrored)
                let right = mirrored.transformed(
                    by: .init(translationX: rect.width - bw + 1 - mirrored.extent.maxX, y: -mirrored.extent.minY))
                result = right.composited(over: strip.composited(over: result)).cropped(to: rect)
            }
        case "135_Border_B", "GHALF_Border_A":
            let trim = id == "GHALF_Border_A" ? "GHALFB" : "135C"
            let inner = rect.insetBy(dx: bw * 0.56, dy: bw * 0.56)
            inset(bw * 1.24, background: black)
            let number = pieces.pick(1, trim == "GHALFB" ? [1, 2] : [1, 2, 3, 4, 5, 7])
            if let resource = filmTexture("Borders/" + trim + "/LR/" + trim + "_LR_\(number).png") {
                let overlay = trim == "GHALFB" ? resource.oriented(.right) : resource
                result = stretch(overlay, to: inner).composited(over: result)
            }
            let tb = pieces.pick(2, trim == "GHALFB" ? [1] : [1, 2])
            if let grain = filmTexture("Borders/" + trim + "/TB/" + trim + "_TB_\(tb).png") {
                let height = max(1, round(inner.width * grain.extent.height / grain.extent.width))
                let strip = stretch(
                    grain, to: CGRect(x: inner.minX, y: inner.maxY - height, width: inner.width, height: height))
                let other = strip.oriented(.down)
                let bottom = other.transformed(
                    by: .init(translationX: inner.minX - other.extent.minX, y: inner.minY - other.extent.minY))
                result = bottom.composited(over: strip.composited(over: result))
            }
            result = result.cropped(to: inner).composited(over: paper)
        case "135_Border_D":
            inset(bw * 0.33, background: black)
            edge("135D/135D_Border_\(pieces.pick(3,[1,2,3,4,5])).png", rect)
        case "M72_Border_A", "M72_Border_A_RDP", "M72_Border_A_P400":
            let inner = rect.insetBy(dx: bw, dy: bw)
            if let mask = filmTexture("Borders/120A/MASK/120A_MASK_\(pieces.pick(1,[1,2])).png") {
                let full = stretch(mask, to: inner).composited(over: CIImage(color: .clear).cropped(to: rect))
                result = frame.applyingFilter(
                    "CIBlendWithAlphaMask", parameters: ["inputMaskImage": full, "inputBackgroundImage": black])
            } else {
                inset(bw, background: black)
            }
            let mark = pieces.pick(2, [1, 2])
            let height = max(3, round(rect.width * 0.0078))
            let top = CGRect(x: bw, y: rect.height - (bw + height) / 2, width: rect.width - bw * 2, height: height)
            if id.hasSuffix("RDP") { edge("120A/TOP/120A_TOP_MARK_RDP_\(mark).jpg", top, light: true) }
            if id.hasSuffix("P400") {
                edge("120A/TOP/120A_TOP_MARK_P400_\(mark).png", top, light: true)
                edge(
                    "120A/TOP/120A_BOTTOM_MARK_P400_\(mark).png",
                    CGRect(x: bw, y: (bw - height) / 2, width: rect.width - 2 * bw, height: height), light: true)
            }
            if style.usesRecoveredLight {
                result = FilmSignal.printHalation(result, opening: inner)
            }
        case "M72_Border_B", "M72_Border_B_EDGE":
            let hasEdge = id.hasSuffix("EDGE")
            let margin = hasEdge ? round(bw * 0.38) : 0
            let band = rect.insetBy(dx: margin, dy: margin)
            let stripHeight = max(2, round(band.width * 328 / 7000))
            let padding = hasEdge ? max(2, round(band.width * 100 / 7000)) : 0
            let matte = band.insetBy(dx: 0, dy: stripHeight + padding + round(bw * 0.25))
            guard !matte.isEmpty else { return input }
            if let mask = filmTexture("Borders/120B/MASK/120B_MASK_\(pieces.pick(1,[1,2])).png") {
                let matteMask = stretch(mask, to: matte).composited(over: CIImage(color: .clear).cropped(to: rect))
                result = frame.applyingFilter(
                    "CIBlendWithAlphaMask",
                    parameters: ["inputMaskImage": matteMask, "inputBackgroundImage": black])
            } else {
                result = frame.cropped(to: matte).composited(over: black)
            }
            for i in 0...1 {
                let idx = pieces.pick(UInt64(4 + i), [1, 2, 3, 4])
                let ribbon = CGRect(
                    x: band.minX, y: i == 0 ? band.minY + padding : band.maxY - stripHeight - padding,
                    width: band.width, height: stripHeight)
                if let holes = filmTexture("Borders/120B/Perforations/120B_PERFORATIONS_\(idx).png") {
                    let strip = stretch(i == 0 ? holes : holes.oriented(.down), to: ribbon)
                    let perforated = paper.applyingFilter(
                        "CIBlendWithAlphaMask",
                        parameters: ["inputMaskImage": strip, "inputBackgroundImage": black])
                    result = perforated.cropped(to: ribbon).composited(over: result)
                }
                if hasEdge {
                    let h = max(1, round(band.width * 65 / 7000))
                    let rim = CGRect(
                        x: band.minX, y: i == 0 ? band.minY : band.maxY - h, width: band.width, height: h)
                    edge("120B/Edge/120B_EDGE_\(idx).png", rim)
                }
            }
            if hasEdge { result = result.cropped(to: band).composited(over: paper) }
        default: inset(bw, background: paper)
        }
        let output = vertical ? result.oriented(.left) : result
        return output.transformed(by: .init(translationX: -output.extent.minX, y: -output.extent.minY)).cropped(
            to: input.extent)
    }
}

extension FilmRenderer {
    /// Keep a shot's flare and speck positions fixed when changing sliders and at full resolution.
    func printWear(_ source: CIImage, recipe: Recipe, seed: Double) -> CIImage {
        let area = source.extent
        var result = source
        let side = min(area.width, area.height)
        if let amount = recipe.leak, amount > 0 {
            let left = Int(abs(seed)) % 2 == 0
            let origin = CIVector(
                x: left ? -side * 0.04 : area.width + side * 0.04, y: area.height * (0.22 + 0.48 * abs(sin(seed))))
            func light(_ color: CIColor, _ radius: Double) -> CIImage {
                CIFilter(
                    name: "CIRadialGradient",
                    parameters: [
                        "inputCenter": origin, "inputRadius0": 0, "inputRadius1": side * radius,
                        "inputColor0": color, "inputColor1": CIColor.black,
                    ])!.outputImage!.cropped(to: area)
            }
            let broad = light(CIColor(red: 0.88, green: 0.045, blue: 0.008), 0.59)
            let hot = light(CIColor(red: 1, green: 0.57, blue: 0.14), 0.24)
            let light = hot.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": broad])
            result = blend(
                light.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": result]),
                over: result, amount: amount * 0.78)
        }
        if let amount = recipe.dust, amount > 0, let dust = dustMask {
            let dx = round(abs(sin(seed)) * 360), dy = round(abs(cos(seed)) * 400)
            let patch = dust.transformed(by: .init(translationX: dx, y: dy)).applyingFilter("CIAffineTile")
            let overlay = patch.transformed(by: .init(scaleX: side / 1200, y: side / 1200)).cropped(to: area)
            result = blend(
                overlay.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": result]),
                over: result, amount: amount * 0.85)
        }
        return result.cropped(to: area)
    }
    private var dustMask: CIImage? {
        let key = "Gloam.print.specks" as NSString
        if let image = textureCache.object(forKey: key) { return image }
        guard
            let ctx = CGContext(
                data: nil, width: 1536, height: 1536, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        var state: UInt64 = 0x12fa85670
        func sample() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 32) / 4294967296
        }
        for _ in 0..<520 {
            let r = 0.5 + sample() * sample() * 2.4
            ctx.setFillColor(gray: 0.5 + sample() * 0.5, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: sample() * 1536, y: sample() * 1536, width: r, height: r * 0.84))
        }
        guard let bitmap = ctx.makeImage() else { return nil }
        let image = CIImage(cgImage: bitmap)
        textureCache.setObject(image, forKey: key, cost: 1536 * 1536)
        return image
    }
}
