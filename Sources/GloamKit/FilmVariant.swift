import Foundation

/// Some archive revisions share the same visible film card. Keep the
/// original identifier for developing those shots without duplicating UI.
enum FilmVariant: String, Codable, CaseIterable, Sendable {
    case c100First = "U2_C1002"
    case ek100Third = "T3_EK100LV3"
    case halfTungsten = "GHALF_500TO"
    case halfDaylight = "GHALF_50DH"
    case negativeSecond = "FX_Neg2"
    case negativeThird = "FX_Neg3"
    case nostalgicSecond = "FX_NN2"
    case chromeSecond = "FX_CC2"
    case mediumSecond = "M72_250DV2"

    var filmID: String {
        switch self {
        case .c100First: return "U2.C100"
        case .ek100Third: return "T3.EK100L"
        case .halfTungsten: return "GHALF.500T"
        case .halfDaylight: return "GHALF.50D"
        case .negativeSecond, .negativeThird: return "FX.NC"
        case .nostalgicSecond: return "FX.NN"
        case .chromeSecond: return "FX.CC"
        case .mediumSecond: return "M72.250D"
        }
    }

    var tone: ToneLayer? {
        var tone = ToneLayer()
        switch self {
        case .c100First: break
        case .ek100Third: tone.shadow = 0.15; tone.white = -0.1; tone.warmth = 10; tone.tint = 7; tone.vibrance = 5
        case .negativeSecond: tone.vibrance = 3
        case .negativeThird: tone.warmth = -15; tone.vibrance = 10
        case .nostalgicSecond: tone.warmth = -50; tone.vibrance = 8
        case .chromeSecond:
            tone.shadow = 0.05; tone.warmth = -15; tone.vibrance = 10
            tone.points = [.zero, CGPoint(x: 190.0 / 255, y: 185.0 / 255), CGPoint(x: 1, y: 1)]
        default: return nil
        }
        return tone
    }
}

extension Recipe {
    var variant: FilmVariant? {
        guard usesMeter, let archiveVariant, archiveVariant.filmID == filmID else { return nil }
        return archiveVariant
    }
    var usesShutterLookup: Bool { filmID == "T3.U400L" || variant == .ek100Third }
    var usesU2V2: Bool { filmID == "U2.CP200" || (filmID == "U2.C100" && variant != .c100First) }

    // Device calibration and the ProRAW adapter are independent passes.
    var appliesDeviceCalibration: Bool {
        guard usesMeter else { return true }
        if variant == .c100First { return true }
        if variant == .ek100Third { return false }
        switch filmID {
        case "CCD12.STD", "GHALF.250D", "GHALF.50D", "GHALF.500T",
            "T3.5205E", "T3.5207E", "T3.5219E", "T3.8552E", "T3.EK100L", "T3.PR400L", "T3.400TX",
            "U2.G200", "U2.U400", "U2.XT400":
            return true
        default: return false
        }
    }
}
