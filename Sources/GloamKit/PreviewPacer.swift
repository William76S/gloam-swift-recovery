import Foundation

/// Keep a timeline rather than measuring from the previous accepted sample.
/// This avoids dropping every other frame of a 25 or 30 fps source.
public struct PreviewPacer: Sendable {
    private var last: Double?
    private var deadline: Double?
    private let period: Double
    public init(maximumFPS: Double = 30) {
        period = 1 / max(1, min(60, maximumFPS))
    }
    public mutating func accepts(_ time: Double) -> Bool {
        guard time.isFinite else { return false }
        defer { last = time }
        if let last, time == last { return false }
        guard let last, let next = deadline, time >= last, time - last < 0.5 else {
            deadline = time + period
            return true
        }
        guard time + 0.0005 >= next else { return false }
        deadline = next + max(1, floor((time + 0.0005 - next) / period) + 1) * period
        return true
    }
}
