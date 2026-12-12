import Foundation

public enum Resources {
    public static var root: URL {
        #if SWIFT_PACKAGE
            return Bundle.module.bundleURL.appendingPathComponent("FilmAssets", isDirectory: true)
        #else
            return Bundle.main.resourceURL!.appendingPathComponent("FilmAssets", isDirectory: true)
        #endif
    }

    public static func image(_ name: String) -> URL? {
        guard !name.contains("/"), !name.isEmpty else { return nil }
        let url = root.appendingPathComponent("Artwork").appendingPathComponent(name + ".png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    static let locales = ["zh-Hans", "zh-Hant", "en-US", "fr", "ko", "ja", "pt-BR", "ru", "vi"]
    static func translations(_ tag: String) -> [String: String]? {
        guard locales.contains(tag) else { return nil }
        let url = root.appendingPathComponent("Strings").appendingPathComponent(tag + ".json")
        guard let raw = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: raw)
    }
    private static let strings: [[String: String]] = {
        let best =
            Bundle.preferredLocalizations(from: locales, forPreferences: Locale.preferredLanguages).first ?? "en-US"
        return (best == "en-US" ? [best] : [best, "en-US"]).compactMap(translations)
    }()
    public static func text(_ key: String, _ fallback: String) -> String {
        strings.lazy.compactMap { $0[key] }.first ?? fallback
    }
}

public struct Film: Identifiable, Hashable, Sendable {
    public let id: String
    private let shortName: String
    var nameKey: String {
        if id.hasPrefix("HF20.") { return "hf20.color.\(summaryKey).name" }
        let key = Self.nameKeys[id] ?? String(id.split(separator: ".").last ?? "").lowercased()
        return "color-profile.\(key).name"
    }
    private static let nameKeys = [
        "U2.G200": "gold200", "FX.NC": "classic-negative", "FX.NCR": "classic-negative-r",
        "FX.NN": "nostalgic-negative", "FX.CC": "classic-positive", "CCD12.STD": "classic",
        "CCD12.SKIN": "natural", "CCD12.BLUE": "landscape", "GRD.STD": "classic", "GRD.NEG": "negative",
        "GRD.POS": "positive", "GRD.POSR2": "gr2-positive", "GRD.MONO": "monochrome",
        "GRD.HIBW": "high-contrast-bw", "T3.400TX": "tx400",
    ]
    public var name: String { Resources.text(nameKey, shortName) }
    public let artwork: String
    public let summaryKey: String
    public let saturation: Double
    public let contrast: Double
    public let warmth: Double
    public let fade: Double
    public let grain: Double
    public let cube: String?
    public var summary: String {
        if id.hasPrefix("HF20.") { return Resources.text("hf20.color.\(summaryKey).summary", "") }
        return Resources.text("color-profile.\(summaryKey).summary", "")
    }

    // Reconstructed starting values. These are editable approximations, not measured curves.
    init(
        _ id: String, _ name: String, _ art: String, _ key: String,
        _ sat: Double, _ contrast: Double, _ warmth: Double, _ fade: Double,
        _ grain: Double, cube: String? = nil
    ) {
        self.id = id
        self.shortName = name
        artwork = art
        summaryKey = key
        saturation = sat
        self.contrast = contrast
        self.warmth = warmth
        self.fade = fade
        self.grain = grain
        self.cube = cube
    }
}

public struct CameraStyle: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let descriptionKey: String
    public let films: [Film]
    public var artwork: String { id + "_Cam_Icon" }
    public var summary: String {
        Resources.text("camera." + descriptionKey + (id == "M72" ? ".max-description" : ".description"), "")
    }
    init(_ id: String, _ name: String, _ key: String, _ films: [Film]) {
        self.id = id; self.name = name; descriptionKey = key; self.films = films
    }
}

public enum Catalog {
    public static let cameras: [CameraStyle] = [
        CameraStyle(
            "T3", "T3", "08-t3n",
            [
                Film("T3.5207E", "5207E", "T3_Color_5207E", "5207e", 0.94, 1.01, 0.22, 0.035, 0.29),
                Film("T3.5219E", "5219E", "T3_Color_K5219", "5219e", 1.07, 1.10, -0.42, 0.03, 0.42),
                Film("T3.EK100L", "EK100L", "T3_Color_EK100L", "ek100l", 1.20, 1.09, 0.12, 0.01, 0.22),
                Film("T3.5205E", "5205E", "T3_Color_5205E", "5205e", 0.88, 1.05, 0.42, 0.069, 0.45),
                Film("T3.8552E", "8552E", "T3_Color_8552", "8552e", 1.08, 1.14, 0.29, 0.064, 0.48),
                Film("T3.400TX", "400TX", "T3_Color_400TX", "tx400", 0, 1.26, 0, 0.03, 0.64),
                Film("T3.U400L", "U400L", "T3_Color_U400L", "u400l", 1.09, 1.02, 0.07, 0.035, 0.36),
                Film("T3.PR400L", "PR400L", "T3_Color_PR400", "pr400l", 1.06, 0.96, 0.14, 0.052, 0.30),
            ]),
        CameraStyle(
            "U2", "U2", "09-u2n",
            [
                Film(
                    "U2.C100", "C100", "U2_Color_C100", "u2-c100", 0.96, 0.98, 0.10, 0.04, 0.30, cube: "U2_Color_1"),
                Film(
                    "U2.G200", "G200", "U2_Color_G200", "u2-gold200", 1.07, 1.08, 0.56, 0.035, 0.35),
                Film("U2.U400", "U400", "U2_Color_U400", "u2-u400", 1.12, 1.07, 0.18, 0.016, 0.41),
                Film("U2.XT400", "XT400", "U2_Color_XT400", "u2-xt400", 0, 1.16, 0, 0.065, 0.68),
                Film(
                    "U2.CP200", "CP200", "U2_Color_CP200", "cp200", 0.93, 1.02, 0.35, 0.052, 0.29,
                    cube: "U2_Color_2"),
            ]),
        CameraStyle(
            "GRD", "GRD", "11-grdn",
            [
                Film("GRD.NEG", "NEG", "GRD_Color_Neg", "grd-negative", 0.93, 0.97, 0.15, 0.023, 0.12),
                Film("GRD.POS", "POS", "GRD_Color_Pos", "grd-positive", 1.22, 1.12, -0.09, 0, 0.08),
                Film("GRD.STD", "STD", "GRD_Color_Std", "grd-classic", 1, 1, 0, 0, 0.04),
                Film("GRD.POSR2", "POS R2", "GRD_Color_POSR2", "gr2-positive", 1.12, 1.07, -0.18, 0.008, 0.16),
                Film("GRD.MONO", "MONO", "GRD_Color_NOMO", "grd-monochrome", 0, 1.10, 0, 0.04, 0.22),
                Film("GRD.HIBW", "HI-BW", "GRD_Color_HIBW", "grd-high-contrast-bw", 0, 1.52, 0, 0.005, 0.76),
            ]),
        CameraStyle(
            "FX", "FX", "12-fxn",
            [
                Film("FX.NC", "NC", "FXD_Color_NC", "fx-classic-negative", 0.84, 1.05, 0.05, 0.049, 0.16),
                Film("FX.NCR", "NC-R", "FXD_Color_NCR", "fx-classic-negative-r", 0.93, 1.13, 0.16, 0.032, 0.24),
                Film("FX.NN", "NN", "FXD_Color_NN", "fx-nostalgic-negative", 0.92, 1.08, 0.56, 0.065, 0.17),
                Film("FX.CC", "CC", "FXD_Color_CC", "fx-classic-chrome", 0.74, 1.11, -0.22, 0.042, 0.14),
            ]),
        CameraStyle(
            "CCD2008", "CCD2008", "07-ccd2008",
            [
                Film("CCD2008.R51", "R-51", "CCD2008_Color_R51", "ccd2008-r51", 1.15, 1.08, 0.16, 0.023, 0.22),
                Film("CCD2008.Z110", "Z110", "CCD2008_Color_Z110", "ccd2008-z110", 0.93, 1.03, 0.35, 0.022, 0.13),
                Film("CCD2008.IP5", "IP5", "CCD2008_Color_IP5", "ccd2008-ip5", 1.12, 1.10, 0.28, 0.007, 0.12),
            ]),
        CameraStyle(
            "CCD12", "CCD12", "13-g12n",
            [
                Film("CCD12.STD", "STD", "CCD12_Color_Classic", "g12-classic", 1.02, 1.09, -0.12, 0.01, 0.08),
                Film("CCD12.SKIN", "SKIN", "CCD12_Color_Natural", "g12-natural", 0.84, 0.97, 0.15, 0.02, 0.05),
                Film("CCD12.BLUE", "BLUE", "CCD12_Color_Vivid", "g12-landscape", 1.29, 1.13, -0.34, 0.008, 0.10),
            ]),
        CameraStyle(
            "GHALF", "G-HALF", "10-ghalfn",
            [
                Film("GHALF.50D", "50D", "GHALF_Color_50D", "ghalf-50d", 0.85, 0.96, 0.40, 0.055, 0.32),
                Film("GHALF.250D", "250D", "GHALF_Color_250D", "ghalf-250d", 0.98, 1.06, 0.14, 0.038, 0.46),
                Film("GHALF.500T", "500T", "GHALF_Color_500T", "ghalf-500t", 1.11, 1.16, -0.52, 0.016, 0.53),
            ]),
        CameraStyle(
            "M72", "M72", "09-m72",
            [
                Film("M72.250D", "250D", "M72_Border_A_P400", "ghalf-250d", 1.02, 1.02, 0.19, 0.031, 0.14)
            ]),
        CameraStyle(
            "G1", "G1", "16-g1",
            [
                Film("G1.250D", "250D", "G1_Cam_Icon", "ghalf-250d", 1.04, 1.06, 0.18, 0.018, 0.24)
            ]),
        CameraStyle(
            "HF20", "HF20", "14-hf20",
            [
                Film("HF20.STD", "STD", "HF20_Color_STD", "standard", 1.04, 1.03, -0.06, 0.018, 0.09),
                Film("HF20.CINEMA", "CINEMA", "HF20_Color_CINEMA", "cinema", 0.91, 1.08, 0.47, 0.066, 0.24),
                Film("HF20.CINEMA2", "CINEMA II", "HF20_Color_CINEMA2", "cinema2", 0.84, 1.17, -0.22, 0.047, 0.29),
            ]),
    ]
    public static let films = cameras.flatMap(\.films)
    public static func style(_ id: String) -> CameraStyle {
        cameras.first { $0.id == id } ?? cameras[0]
    }
    public static func film(_ id: String) -> Film {
        films.first { $0.id == id } ?? films[0]
    }
    public static func camera(for film: Film) -> CameraStyle {
        cameras.first { $0.films.contains(film) } ?? cameras[0]
    }
    public static func link(_ url: URL) -> Film? {
        guard url.scheme == "gloamcam", url.host == "shoot" else { return nil }
        let value = url.lastPathComponent
        return films.first { $0.id == value } ?? cameras.first { $0.id == value }?.films.first
    }
}

extension CameraStyle {
    public static var menuOrder: [CameraStyle] {
        ["CCD2008", "M72", "G1", "U2", "GHALF", "GRD", "FX", "CCD12", "HF20", "T3"].map(Catalog.style)
    }
    public var menuFilms: [Film] {
        let names: [String]
        switch id {
        case "GRD": names = ["STD", "NEG", "POS", "POSR2", "MONO", "HIBW"]
        case "U2": names = ["XT400", "C100", "U400", "G200", "CP200"]
        case "GHALF": names = ["250D", "50D", "500T"]
        case "G1", "M72": return []
        default: return films
        }
        return names.compactMap { code in films.first { $0.id == id + "." + code } }
    }
    public var tags: [String] {
        let keys: [String]
        switch id {
        case "CCD2008": keys = ["ccd", "portrait"]
        case "CCD12": keys = ["digital", "portrait"]
        case "HF20": keys = ["ccd", "video", "portrait"]
        case "M72": keys = ["sunny", "portrait", "landscape"]
        case "GRD", "FX": keys = ["portrait", "documentary"]
        default: keys = ["sunny", "flash"]
        }
        return keys.map { Resources.text("film-menu.tag." + $0, $0.capitalized) }
    }
    public var frames: [String] {
        switch id {
        case "T3", "G1": return ["135_Border_A", "135_Border_B", "135_Border_D"]
        case "GHALF": return ["135_Border_A", "GHALF_Border_A"]
        case "M72":
            return ["M72_Border_A", "M72_Border_A_RDP", "M72_Border_A_P400", "M72_Border_B", "M72_Border_B_EDGE"]
        default: return []
        }
    }
    public var imprints: [String] {
        switch id {
        case "T3", "U2": return ["A", "B", "C"]
        case "CCD12": return ["A", "B"]
        default: return []
        }
    }
    public var aspectOptions: [Crop] {
        switch id {
        case "FX", "GRD": return [.sensor, .classic, .square, .wide, .cinema]
        case "HF20": return [.sensor, .wide, .square, .classic]
        default: return []
        }
    }
    public var preferredFilm: Film {
        switch id {
        case "U2": return Catalog.film("U2.U400")
        case "HF20": return Catalog.film("HF20.CINEMA")
        default: return films[0]
        }
    }
}

extension Recipe {
    public static func initial(for camera: CameraStyle) -> Self {
        var r = Recipe(film: camera.preferredFilm)
        r.adoptCaptureOptics()
        switch camera.id {
        case "T3", "U2", "G1": r.crop = .classic
        case "M72": r.crop = .print
        default: r.crop = .sensor
        }
        if camera.id == "T3" || camera.id == "G1" { r.border = true; r.borderID = "135_Border_B" }
        if let d = camera.imprints.last { r.dateStamp = true; r.dateID = camera.id == "CCD12" ? "A" : d }
        if ["FX", "CCD12"].contains(camera.id) { r.halation = 0.125 }
        if camera.id == "CCD2008" { r.useCCDNoise = true }
        if camera.id == "GRD" { r.diffusion = 0.25 }
        if camera.id == "HF20" { r.retroVideo = true }
        return r
    }
    public mutating func selectFilm(_ f: Film) {
        let next = Catalog.camera(for: f)
        if camera.id != next.id {
            let old = self
            self = .initial(for: next)
            negativeGeometry = old.negativeGeometry
            balanceInput = old.balanceInput
            lutSceneEV = old.lutSceneEV
            rawZoom = old.rawZoom; calibration = old.calibration; rawDevelopment = old.rawDevelopment;
            negativeExposure = old.negativeExposure
            ev = old.ev; temperature = old.temperature; tint = old.tint
            saturation = old.saturation; highlights = old.highlights
            if old.contrast != old.defaultContrast { contrast = old.contrast }
            shadows = old.shadows; grain = old.grain
            filmID = f.id
            flashFired = old.flashFired
            appleProRAW = old.appleProRAW
            if usesMeter, let meter = old.captureMeter { applyMeter(meter) }
            if old.sharpness != (old.optics?.sharpen?.amount ?? 0) {
                sharpness = old.sharpness / old.maximumSharpness * maximumSharpness
            }
            return
        }
        filmID = f.id
    }
}
