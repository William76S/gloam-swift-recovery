import Foundation

/// Resolve a single gesture against the actual aspect-fit image. Empty letterbox
/// space must never become scrollable, even at a high magnification.
public struct PhotoPaging: Sendable {
    public let viewport: CGSize
    public let image: CGSize
    public let scale: CGFloat
    public let start: CGSize

    public init(viewport: CGSize, image: CGSize, scale: CGFloat, start: CGSize) {
        self.viewport = viewport
        self.image = image
        self.scale = min(6, max(1, scale))
        self.start = start
    }
    public var travel: CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height)
        return CGSize(
            width: max(0, (image.width * fit * scale - viewport.width) / 2),
            height: max(0, (image.height * fit * scale - viewport.height) / 2))
    }
    public func clamp(_ p: CGSize) -> CGSize {
        let reach = travel
        return CGSize(
            width: max(-reach.width, min(reach.width, p.width)),
            height: max(-reach.height, min(reach.height, p.height)))
    }
    public func zoomAt(_ p: CGPoint) -> CGSize {
        clamp(
            CGSize(
                width: (viewport.width / 2 - p.x) * (scale - 1), height: (viewport.height / 2 - p.y) * (scale - 1)))
    }
    public struct Motion: Equatable, Sendable {
        public let offset: CGSize
        public let slide: CGFloat
        public let pull: CGFloat
        public let page: Int
        public let dismiss: Bool
    }
    public func motion(translation drag: CGSize, projected: CGSize, previous: Bool, next: Bool) -> Motion {
        let x = drag.width, y = drag.height
        let anchor = clamp(start)
        let target = clamp(CGSize(width: anchor.width + x, height: anchor.height + y))
        let remainder = x - (target.width - anchor.width)
        let atRest = scale <= 1.001
        let horizontal = abs(x) > abs(y) * 1.2
        let slide = horizontal ? remainder : 0
        let beyond = (slide > 0 && !previous) || (slide < 0 && !next)
        let width = max(viewport.width, 1)
        let distance = min(width, abs(slide))
        let stretch = beyond ? width * 0.16 * distance / (distance + width * 0.16) : distance
        let threshold = min(92, width * 0.24)
        let predicted = (slide + 0.45 * (projected.width - x)) * (slide < 0 ? -1 : 1)
        let turning = !beyond && (distance >= threshold || (distance > (atRest ? 24 : 42) && predicted > threshold))
        let pull = atRest && y > 0 && y > abs(x) * 1.15 ? y : 0
        let closing =
            pull > min(115, viewport.height * 0.2) || (pull > 44 && projected.height > viewport.height * 0.36)
        return Motion(
            offset: target, slide: slide < 0 ? -stretch : stretch, pull: pull,
            page: turning ? (slide < 0 ? 1 : -1) : 0, dismiss: closing)
    }
}
