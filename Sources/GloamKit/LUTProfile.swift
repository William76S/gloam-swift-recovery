import Foundation
import CryptoKit

/// Names are relative to the pipeline resource bundle. The digest identifies
/// the file on disk, not the contents or the colour response.
struct LUTResource: Hashable, Sendable {
    let name: String
    var isHald: Bool { name.hasSuffix(".png") }
    var packagedName: String {
        let hash = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return isHald ? "hald_\(hash).lhald" : "cube_\(hash).lcube"
    }
}

struct LUTMix: Equatable, Sendable {
    let resource: LUTResource
    let weight: Double
}

struct LUTProfile: Sendable {
    enum Mode: Sendable {
        case matrix(String, flashRatio: Double)
        case single(String)
        case masked(light: String, dark: String, mask: String)
    }
    enum Tool: Sendable {
        case standard(String)
        case original(String, Double)
    }
    let mode: Mode
    let tool: Tool?
    init(_ mode: Mode, tool: Tool? = nil) { self.mode = mode; self.tool = tool }
    private static let t3Tool = Tool.original("Matrix/01_T3/08_T3U400L/U400L_Color.cube", 1)
    private static let u2Tool = Tool.standard("U2_Color_2")
    static let all: [String: Self] = [
        "T3.5207E": .init(.matrix("Matrix/01_T3/01_T3K5207/T3K5207V3", flashRatio: 0.8), tool: t3Tool),
        "T3.5219E": .init(.matrix("Matrix/01_T3/02_T3K5219/T3K5219", flashRatio: 0.5), tool: t3Tool),
        "T3.EK100L": .init(.matrix("Matrix/01_T3/03_T3EK100V2/T3EK100V2", flashRatio: 0.3), tool: t3Tool),
        "T3.5205E": .init(.matrix("Matrix/01_T3/04_T3K52052/T3K52052", flashRatio: 0.1), tool: t3Tool),
        "T3.8552E": .init(.matrix("Matrix/01_T3/05_T38552/T38552", flashRatio: 0.25), tool: t3Tool),
        "T3.400TX": .init(.matrix("Matrix/01_T3/06_T3TX400V2/T3TX400V2", flashRatio: 0)),
        "T3.PR400L": .init(.matrix("Matrix/01_T3/07_T3PR400/T3PR400", flashRatio: 0.8), tool: t3Tool),
        "T3.U400L": .init(
            .masked(
                light: "Matrix/01_T3/08_T3U400L/U400L_Light(+1).cube",
                dark: "Matrix/01_T3/08_T3U400L/U400L_Light(-1).cube", mask: "LinearMasks/U400L_Mask.jpg"),
            tool: t3Tool),
        "T3_EK100LV3": .init(
            .masked(
                light: "Matrix/01_T3/09_T3EK100V3/EK100L_Light(-S).cube",
                dark: "Matrix/01_T3/09_T3EK100V3/EK100L_Light(-1).cube", mask: "LinearMasks/U400L_Mask.jpg")),
        "U2.XT400": .init(.matrix("Matrix/02_U2/01_U2XTRA400V2/U2XTRA400V2", flashRatio: 0.5), tool: u2Tool),
        "U2_C1002": .init(.matrix("Matrix/02_U2/02_U2C100V2/U2C100V2", flashRatio: 0.5)),
        "U2.U400": .init(.matrix("Matrix/02_U2/03_U2U400V2/U2U400V2", flashRatio: 0.5), tool: u2Tool),
        "U2.G200": .init(.matrix("Matrix/02_U2/04_U2G200/U2G200", flashRatio: 0.5), tool: u2Tool),
        "U2.C100": .init(.single("Matrix/02_U2/06_U2C100V2/U2C100V2_Color_1.cube"), tool: .standard("U2_Color_1")),
        "GRD.NEG": .init(.single("Matrix/03_GRD/01_GRDNEG2/2_5200K.cube")),
        "GRD.POS": .init(.single("Matrix/03_GRD/02_GRDPOS2/2_5200K.cube")),
        "GRD.STD": .init(.single("Matrix/03_GRD/03_GRDSTD/2_5200K.cube")),
        "GRD.MONO": .init(.single("Matrix/03_GRD/05_GRDNOMO/2_5200K.cube")),
        "GRD.POSR2": .init(.single("Matrix/03_GRD/07_GRDPOSR2/2_5200K.cube")),
        "GRD.HIBW": .init(.single("Matrix/03_GRD/08_GRDHBW/2_5200K.cube")),
        "FX.NC": .init(.single("Matrix/04_FX/01_FXNC2/2_5200K.cube")),
        "FX_Neg2": .init(.single("Matrix/04_FX/01_FXNCV2/2_5200K.cube")),
        "FX_Neg3": .init(.single("Matrix/04_FX/01_FXNCV3/2_5200K.cube")),
        "FX.NCR": .init(.single("Matrix/04_FX/01_FXNCV3/2_5200K.cube")),
        "FX.NN": .init(.single("Matrix/04_FX/02_FXNN2/2_5200K.cube")),
        "FX_NN2": .init(.single("Matrix/04_FX/02_FXNNV2/2_5200K.cube")),
        "FX.CC": .init(.single("Matrix/04_FX/03_FXCC2/2_5200K.cube")),
        "FX_CC2": .init(.single("Matrix/04_FX/03_FXCCV2/2_5200K.cube")),
        "CCD12.STD": .init(.matrix("Matrix/05_CCD12/01_CCD12_STD/CCD12_STD", flashRatio: 0.5)),
        "CCD12.SKIN": .init(.matrix("Matrix/05_CCD12/02_CCD12_SKIN/CCD12_SKIN", flashRatio: 0.5)),
        "CCD12.BLUE": .init(.matrix("Matrix/05_CCD12/03_CCD12_BLUE/CCD12_BLUE", flashRatio: 0.5)),
        "GHALF.250D": .init(.matrix("Matrix/06_GHALF/01_GHALF250D/GHALF250D", flashRatio: 0.1)),
        "GHALF.500T": .init(.matrix("Matrix/06_GHALF/03_GHALF500TV2/GHALF500TV2", flashRatio: 0.5)),
        "GHALF_50DH": .init(.matrix("Matrix/06_GHALF/04_GHALF50DH/GHALF50DH", flashRatio: 0.2)),
        "GHALF_500TO": .init(.matrix("Matrix/06_GHALF/05_GHALF500TO/GHALF500TO", flashRatio: 0.5)),
        "GHALF.50D": .init(.matrix("Matrix/06_GHALF/06_GHALF50D/GHALF50D", flashRatio: 0.2)),
        "CCD2008.R51": .init(.single("Matrix/07_CCD2008/01_CCD2008STD/2_5200K.cube")),
        "CCD2008.Z110": .init(.single("Matrix/07_CCD2008/02_CCD2008Z110/2_5200K.cube")),
        "CCD2008.IP5": .init(
            .single("Matrix/07_CCD2008/03_CCD2008IP5/2_5200K.cube"),
            tool: .original("Matrix/07_CCD2008/03_CCD2008IP5/IP5_HighlightWarm_v1.cube", 0.77)),
        "M72.250D": .init(.single("Matrix/09_M72/01_M72_250D/2_5200K.cube")),
        "G1.250D": .init(.single("Matrix/09_M72/01_M72_250D/2_5200K.cube")),
        "M72_250DV2": .init(.single("Matrix/09_M72/01_M72_250D/2_5200K.cube")),
    ]

    static let temperatures = [3500, 5200, 6500]

    // Use a single sample on a stop or outside the measured range.
    static func axis(_ x: Double, samples: [Double]) -> [(Int, Double)] {
        guard x.isFinite, x > samples[0] else { return [(0, 1)] }
        guard let i = samples.firstIndex(where: { $0 >= x }) else { return [(samples.count - 1, 1)] }
        if samples[i] == x { return [(i, 1)] }
        let f = (x - samples[i - 1]) / (samples[i] - samples[i - 1])
        return [(i - 1, 1 - f), (i, f)]
    }

    func inputs(sceneEV: Double?, kelvin: Double, flash: Bool) -> [LUTMix] {
        switch mode {
        case .single(let name), .masked(let name, _, _):
            return [LUTMix(resource: LUTResource(name: name), weight: 1)]
        case .matrix(let path, let flashRatio):
            let levels: [(Int, Double)]
            if flash {
                levels = [(2, 1 - flashRatio), (3, flashRatio)]
            } else if let sceneEV, sceneEV.isFinite {
                let stops: [Double]
                if path.hasPrefix("Matrix/06_GHALF/") {
                    stops = [4.87, 7.87, 9.87, 14.96, 16.96]
                } else if path.hasSuffix("/T3K52052") {
                    stops = [4.87, 6.87, 9.87, 16.96, 18.96]
                } else {
                    stops = [3.87, 6.87, 9.18, 14.96, 18.96]
                }
                levels = Self.axis(sceneEV, samples: stops)
            } else {
                levels = [(0, 1)]
            }
            let balance = Self.axis(
                kelvin.isFinite ? kelvin.rounded() : 5500, samples: Self.temperatures.map(Double.init))
            return levels.flatMap { level, a in
                balance.compactMap { index, b in
                    guard a * b > 0 else { return nil }
                    let resource = LUTResource(name: "\(path)_\(level)_\(Self.temperatures[index])K.png")
                    return LUTMix(resource: resource, weight: a * b)
                }
            }
        }
    }
}
