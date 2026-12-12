import Foundation

/// Preserve the native fraction in a recipe. Integer dial positions would
/// round 1/8 and 1/32, changing the selected grade on a round trip.
public enum TextureGrades: String, CaseIterable, Sendable {
    case mist, halation, diffusion
    public var levels: [Double] {
        switch self {
        case .mist: return [1.0 / 32, 1.0 / 16, 0.125, 0.25, 0.5, 1]
        case .halation: return [0.125, 0.25, 0.5, 1]
        case .diffusion: return [0.25, 0.5, 1, 2]
        }
    }
    public func title(_ value: Double) -> String {
        if value <= 0 { return Resources.text("camera.state.disabled", "Off") }
        if levels.contains(value) {
            return value < 1 ? "1/" + String(Int(1 / value)) : String(Int(value))
        }
        return String(format: "%.3g", value)
    }
    public func value(_ recipe: Recipe) -> Double {
        switch self {
        case .mist: return recipe.mist
        case .halation: return recipe.halation ?? 0
        case .diffusion: return recipe.diffusion ?? 0
        }
    }
    public func set(_ level: Double, in recipe: inout Recipe) {
        guard level == 0 || levels.contains(level) else { return }
        switch self {
        case .mist: recipe.mist = level
        case .halation: recipe.halation = level
        case .diffusion: recipe.diffusion = level
        }
    }

    /// Read enum case names, fraction strings, simple grade objects and
    /// literal strengths from the two generations of album manifest.
    func read(_ any: Any?) -> Double? {
        let record = any as? [String: Any]
        let raw: Any? = record?["gradeCode"] ?? record?["grade"] ?? record?["code"] ?? any
        let number: Double?
        if let value = raw as? NSNumber {
            guard CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            number = value.doubleValue
        } else if let value = raw as? String {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let names: [String: Double] = [
                "off": 0, "none": 0, "disabled": 0, "onethirtysecond": 1.0 / 32, "onesixteenth": 1.0 / 16,
                "oneeighth": 0.125, "onefourth": 0.25, "onehalf": 0.5, "one": 1, "two": 2,
            ]
            if normalized.hasPrefix("1/"), let denominator = Double(normalized.dropFirst(2)), denominator.isFinite,
                denominator > 0
            {
                number = 1 / denominator
            } else {
                number = names[normalized] ?? Double(normalized)
            }
        } else {
            return nil
        }
        guard let number, number.isFinite, number >= 0, number <= (levels.last ?? 1) else { return nil }
        return number
    }
}

public extension DevelopControl {
    var grades: TextureGrades? {
        switch self {
        case .halation: return .halation
        case .diffusion: return .diffusion
        case .mist: return .mist
        default: return nil
        }
    }
}
