import CoreImage
import Foundation
import ImageIO
#if os(iOS)
    import Darwin
#endif

/// The bundled 190 by 190 RGB images contain 33 red samples, 33 green rows and
/// 33 blue slices in raster order. The 163 pixels after the last white sample
/// belong to the square container, not to another slice.
extension ColorCube {
    public init(packed33 image: CGImage) throws {
        guard image.width == 190, image.height == 190,
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: 190, height: 190, bitsPerComponent: 8, bytesPerRow: 190 * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let source = context.data?.assumingMemoryBound(to: UInt8.self)
        else { throw CameraProblem.brokenCube }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: 190, height: 190))
        let samples = 33 * 33 * 33
        var rgb = [SIMD4<Float>]()
        rgb.reserveCapacity(samples)
        try withExtendedLifetime(context) {
            for i in 0..<samples {
                let p = source + i * 4
                guard p[3] == 255 else { throw CameraProblem.brokenCube }
                rgb.append(SIMD4(Float(p[0]) / 255, Float(p[1]) / 255, Float(p[2]) / 255, 1))
            }
        }
        self.init(dimension: 33, rgba: rgb.withUnsafeBytes { Data($0) })
    }
}

public enum DeviceCalibration: String, Codable, CaseIterable, Sendable {
    case thirteen = "13", thirteenS = "13s", fifteen = "15", sixteen = "16", seventeen = "17"
    public static func match(_ camera: String) -> DeviceCalibration? {
        let name = camera.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.contains("iphone 13s") { return .thirteenS }
        if name.contains("iphone 13") { return .thirteen }
        if name.contains("iphone 15") { return .fifteen }
        if name.contains("iphone 16") { return .sixteen }
        if name.contains("iphone 17") || name.contains("iphone17")
            || ["iphone18,1", "iphone18,2", "iphone18,3", "iphone18,4"].contains(name)
        {
            return .seventeen
        }
        return nil
    }

    static func fromArchive(_ value: String) -> Self? {
        let id = value.lowercased()
        return Self.allCases.first { model in
            let asset = model.rawValue + "_calibration"
            return [model.rawValue, asset, "calibration/" + asset, "device.calibration/" + asset].contains(id)
        } ?? match(id)
    }
    /// Never infer the capture hardware of an imported file from the editing device.
    public static let local: DeviceCalibration? = {
        #if os(iOS) && !targetEnvironment(simulator)
            var info = utsname()
            guard uname(&info) == 0 else { return nil }
            let id = withUnsafeBytes(of: &info.machine) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            switch id {
            case "iPhone14,2", "iPhone14,3", "iPhone14,4", "iPhone14,5": return .thirteen
            case "iPhone15,4", "iPhone15,5", "iPhone16,1", "iPhone16,2": return .fifteen
            case "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4", "iPhone17,5": return .sixteen
            default: return match(id)
            }
        #else
            return nil
        #endif
    }()
}

public enum EdgeResponse: String, CaseIterable, Sendable {
    case light = "01_Tool_Light_Low", fx = "01_Tool_Light_Low_FX", lowCurve = "02_Tool_LowCurv12985"
    case blue = "04_Tool_LowBlue2", deepBlue = "04_Tool_LowBlue3", t3 = "07_Tool_LowBlue_T3"

    static func response(for film: Film) -> Self? {
        switch film.id {
        case "T3.5207E", "T3.5219E": return .t3
        case "T3.EK100L", "T3.5205E", "T3.8552E", "T3.PR400L", "T3.400TX": return .lowCurve
        case "GHALF.500T": return .blue
        case "M72.250D": return .deepBlue
        default:
            switch Catalog.camera(for: film).id {
            case "FX": return .fx
            case "CCD12": return .lowCurve
            case "CCD2008", "GRD", "U2", "T3", "GHALF", "G1": return .light
            default: return nil
            }
        }
    }
}

extension FilmRenderer {
    public func calibration(_ model: DeviceCalibration) throws -> ColorCube {
        try packedTable(path: "Calibration/" + model.rawValue + "_Calibration")
    }
    public func vignetteTable(_ type: EdgeResponse) throws -> ColorCube {
        try packedTable(path: "Tools/Vignette/" + type.rawValue)
    }
    private func packedTable(path: String) throws -> ColorCube {
        let key = "packed:" + path
        lock.lock()
        if let table = tables[key] { lock.unlock(); return table }
        lock.unlock()
        let url = Resources.root.appendingPathComponent("Textures/" + path + ".png")
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { throw CameraProblem.missingResource }
        let table = try ColorCube(packed33: img)
        lock.lock(); tables[key] = table; lock.unlock()
        return table
    }

    /// Treat the optical map as coverage, preserving the center of the frame.
    /// Assignments not named for a single profile and blend strengths are estimates.
    func lensTexture(_ name: String) -> CIImage? {
        let map: [String: String] = [
            "T3": "05_T3_Vignette.png", "GHALF": "05_T3_Vignette.png",
            "CCD12": "03_G12_Vignette.png", "CCD2008": "02_CCD2008_Vignette.jpg",
            "GRD": "01_GR4_Vignette.png", "FX": "04_FX_Vignette.png",
        ]
        return map[name].flatMap { filmTexture("CameraVignette/" + $0) }
    }

    func edgeColor(_ image: CIImage, style: Recipe, lens: CIImage?) throws -> CIImage {
        let area = image.extent
        let name = style.camera.id
        guard style.vignette > 0 else { return image }
        if let preset = style.optics?.lens {
            return try applyLens(
                preset, to: image, control: style.vignette, texture: lens,
                response: style.usesSensorResponse ? style.filmID : nil)
        }
        guard let response = EdgeResponse.response(for: style.film) else {
            return image.applyingFilter(
                "CIVignette", parameters: ["inputIntensity": 1.8 * style.vignette, "inputRadius": 1.5])
        }
        let mask: CIImage
        if let texture = lens ?? lensTexture(name) {
            let oriented = area.width < area.height ? texture.oriented(.right) : texture
            let lens = stretch(oriented, to: area)
            // Normalize the falloff in display space before using it as a blend mask.
            let peak: CGFloat
            switch name {
            case "GRD": peak = 128 / 255
            case "CCD2008": peak = 162 / 255
            case "CCD12": peak = 130 / 255
            case "FX": peak = 137 / 255
            default: peak = 138 / 255
            }
            let luma = CIVector(x: -0.2126 / peak, y: -0.7152 / peak, z: -0.0722 / peak, w: 0)
            mask = lens.applyingFilter("CILinearToSRGBToneCurve").applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": luma, "inputGVector": luma, "inputBVector": luma,
                    "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
                ]
            ).applyingFilter("CIColorClamp")
        } else {
            let center = CIVector(x: area.midX, y: area.midY)
            let radius = hypot(area.width, area.height) * 0.5
            guard
                let radial = CIFilter(
                    name: "CIRadialGradient",
                    parameters: [
                        "inputCenter": center, "inputRadius0": radius * 0.30,
                        "inputRadius1": radius, "inputColor0": CIColor.black, "inputColor1": CIColor.white,
                    ])?.outputImage
            else { return image }
            mask = radial.cropped(to: area)
        }
        let edge = apply(try vignetteTable(response), to: image)
        let toned = edge.applyingFilter(
            "CIBlendWithMask", parameters: ["inputBackgroundImage": image, "inputMaskImage": mask])
        return blend(toned, over: image, amount: min(1, style.vignette * 1.7))
    }

    /// A scanned lens map describes relative illumination. The radial and
    /// LUT variants instead describe a center and feather in normalized space.
    private func applyLens(
        _ lens: LensProfile, to image: CIImage, control: Double, texture: CIImage?, response: String?
    ) throws
        -> CIImage
    {
        let area = image.extent
        let mask: CIImage
        // A measured/radial falloff attenuates light. Express its strength
        // as an exposure change so stronger controls preserve shadow detail.
        let gain = max(0, control / 0.18) * lens.strength
        let edge: CIImage
        var opacity = 1.0
        switch lens.kind {
        case .measured(let file):
            guard let scan = texture ?? filmTexture("CameraVignette/" + file) else {
                throw CameraProblem.missingResource
            }
            let oriented = area.width < area.height ? scan.oriented(.right) : scan
            if response != nil {
                let light = stretch(oriented, to: area).applyingFilter("CILinearToSRGBToneCurve")
                func applyScan(_ input: CIImage, _ amount: Double) -> CIImage {
                    let mixed = light.applyingFilter(
                        "CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: input])
                    return blend(mixed, over: input, amount: amount)
                }
                let first = applyScan(image, min(1, gain))
                return gain > 1 ? applyScan(first, min(1, gain - 1)) : first
            }
            let peak: CGFloat = file == "01_GR4_Vignette.png" ? 128.0 / 255 : 138.0 / 255
            let channel = CIVector(x: -0.2126 / peak, y: -0.7152 / peak, z: -0.0722 / peak, w: 0)
            mask = stretch(oriented, to: area).applyingFilter("CILinearToSRGBToneCurve").applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": channel, "inputGVector": channel, "inputBVector": channel,
                    "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
                ]
            ).applyingFilter("CIColorClamp")
            edge = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -gain])
        case .table, .radial:
            let radius = hypot(area.width, area.height) / 2
            guard
                let ramp = CIFilter(
                    name: "CIRadialGradient",
                    parameters: [
                        "inputCenter": CIVector(x: area.midX, y: area.midY),
                        "inputRadius0": radius * lens.center, "inputRadius1": radius * lens.feather,
                        "inputColor0": CIColor.black, "inputColor1": CIColor.white,
                    ])?.outputImage
            else { throw CameraProblem.cannotRender }
            mask = ramp.cropped(to: area).applyingFilter(
                "CIGammaAdjust", parameters: ["inputPower": 1.0 + lens.falloff])
            if case .table(let table) = lens.kind {
                edge = apply(try vignetteTable(table), to: image)
                opacity =
                    control <= 0.18 ? gain : lens.strength + (1 - lens.strength) * min(1, (control - 0.18) / 0.82)
            } else if let response {
                return lensFalloff(image, mask: mask, gain: gain, profile: response)
            } else {
                edge = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -gain])
            }
        }
        let corrected = edge.applyingFilter(
            "CIBlendWithMask", parameters: ["inputBackgroundImage": image, "inputMaskImage": mask]
        ).cropped(to: area)
        return blend(corrected, over: image, amount: opacity)
    }
    func colorLayer(_ input: CIImage, film: Film, warmth: Double) throws -> CIImage {
        guard let tool = film.cube, !overrides.contains(film.id) else { return input }
        var toned = apply(try cube(tool), to: input)
        if film.id == "U2.CP200" && warmth < 0 {
            toned = blend(
                apply(try cube("U2C100V2_LowTempAdd"), to: toned), over: toned, amount: min(1, -warmth * 0.6))
        }
        if film.id == "U2.C100", let rawMask = filmTexture("LinearMasks/U2C100V2_Mask.jpg") {
            let rect = input.extent
            let mask = stretch(rect.width < rect.height ? rawMask.oriented(.right) : rawMask, to: rect)
            toned = toned.applyingFilter(
                "CIBlendWithMask", parameters: ["inputBackgroundImage": input, "inputMaskImage": mask])
        }
        return blend(toned, over: input, amount: 0.58)
    }
}
