import Foundation

/// A continuous sweep adds or removes a range based on its starting tile.
/// Reversing the sweep restores the original state outside the shortened range.
public struct AlbumSelection: Sendable {
    private let ids: [UUID]
    public let start: Int
    public private(set) var end: Int
    private let prior: Set<UUID>
    private let adding: Bool

    public init?(start: UUID, ids: [UUID], selected: Set<UUID>) {
        guard let index = ids.firstIndex(of: start) else { return nil }
        self.ids = ids
        self.start = index
        end = index
        prior = selected
        adding = !selected.contains(start)
    }
    public mutating func update(to id: UUID) -> Set<UUID> {
        if let index = ids.firstIndex(of: id) { end = index }
        let range = ids[min(start, end)...max(start, end)]
        return adding ? prior.union(range) : prior.subtracting(range)
    }
    public func adjacent(_ direction: Int, columns: Int) -> UUID? {
        guard direction != 0 else { return nil }
        let index = max(0, min(ids.count - 1, end + direction * max(1, columns)))
        return index == end ? nil : ids[index]
    }
}
