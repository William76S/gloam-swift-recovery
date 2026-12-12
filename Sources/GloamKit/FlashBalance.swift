import Foundation

/// Paired temperature/tint constants in the 1.5.1 profile configurations.
/// The association to flash white balance is reconstructed from field order.
/// Never use these numbers as the normal daylight white balance.
public struct FlashBalance: Equatable, Sendable {
    public let temperature: Float
    public let tint: Float
    init(_ temperature: Float, _ tint: Float) { self.temperature = temperature; self.tint = tint }
    public static func forFilm(_ filmID: String, model: OpticalModel? = .pipeline) -> FlashBalance? {
        if model == .legacy {
            switch filmID {
            case "U2.XT400": return .init(4500, 5)
            case "T3.8552E", "M72.250D": return .init(4750, 6)
            case "CCD12.STD", "CCD12.SKIN", "CCD12.BLUE": return .init(4900, 23)
            case "FX.NC", "FX.NN", "FX.CC": return .init(4500, 8)
            default: break
            }
        }
        if let model {
            switch filmID {
            case "CCD2008.R51", "CCD2008.IP5", "CCD2008.Z110": return model == .pipeline ? .init(4900, 23) : nil
            case "T3.U400L": return model == .pipeline ? .init(4200, 18) : nil
            case "GRD.STD", "GRD.NEG", "GRD.POS", "GRD.POSR2", "GRD.MONO", "GRD.HIBW", "G1.250D", "M72.250D":
                return .init(4400, 8)
            default: break
            }
        }
        switch filmID {
        case "T3.5207E", "T3.5219E", "T3.EK100L", "T3.PR400L", "T3.400TX": return .init(4200, 18)
        case "T3.5205E": return .init(4300, 10)
        case "T3.8552E": return .init(4400, 14)
        case "U2.C100", "U2.G200", "U2.U400", "U2.CP200": return .init(4500, 5)
        case "U2.XT400": return .init(4300, 4)
        case "GHALF.250D": return .init(4500, 6)
        case "GHALF.500T": return .init(4550, 6)
        case "GHALF.50D": return .init(4500, 10)
        case "CCD12.STD": return .init(4900, 18)
        case "CCD12.SKIN", "CCD12.BLUE": return .init(4900, 13)
        default: return nil
        }
    }
}

extension Recipe {
    public var flashBalance: FlashBalance? {
        guard flashFired == true else { return nil }
        if variant == .halfTungsten { return FlashBalance(4750, 6) }
        return FlashBalance.forFilm(film.id, model: opticalModel)
    }
}
