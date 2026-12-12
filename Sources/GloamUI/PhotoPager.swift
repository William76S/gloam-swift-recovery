import SwiftUI
import AVKit
#if SWIFT_PACKAGE
    import GloamKit
#endif

/// Keep the working set small. A new revision has a different URL, so an older
/// decode cannot replace the image just saved by the editor.
actor AlbumImages {
    static let shared = AlbumImages()
    private let previews = NSCache<NSString, CGImage>()
    private let full = NSCache<NSString, CGImage>()
    init() {
        previews.totalCostLimit = 32 * 1024 * 1024
        full.totalCostLimit = 72 * 1024 * 1024
        full.countLimit = 3
    }
    func image(_ url: URL, limit: Int) throws -> CGImage {
        try Task.checkCancellation()
        let cache = limit <= 540 ? previews : full
        let key = (url.path + "#" + String(limit)) as NSString
        if let value = cache.object(forKey: key) { return value }
        let renderer = FilmRenderer.shared
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let picture = try renderer.decode(data, maxSide: limit)
        try Task.checkCancellation()
        let value = try renderer.cgImage(picture)
        cache.setObject(value, forKey: key, cost: value.bytesPerRow * value.height)
        return value
    }
    func removeAll() {
        previews.removeAllObjects(); full.removeAllObjects()
    }
}

private struct ResidentPhoto: View {
    let shot: Shot
    let roll: PhotoRoll
    let active: Bool
    let comparing: Bool
    let reportSize: (CGSize) -> Void
    @State private var image: CGImage?
    @State private var comparison: CGImage?
    @State private var loaded: URL?
    @State private var failed = false
    private var key: URL { active ? roll.output(shot) : roll.preview(shot) }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: comparing ? comparison ?? image : image, scale: 1)
                    .resizable().interpolation(.high).scaledToFit()
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if active {
                ProgressView()
            }
        }
        .task(id: key) {
            let requested = key
            let isMain = active
            failed = false
            if !isMain || loaded != requested { comparison = nil }
            if image == nil || !isMain {
                let thumb = try? await AlbumImages.shared.image(roll.preview(shot), limit: 540)
                guard !Task.isCancelled else { return }
                if let thumb { image = thumb }
            }
            if isMain {
                do {
                    let frame = try await AlbumImages.shared.image(requested, limit: 2750)
                    try Task.checkCancellation()
                    image = frame; loaded = requested
                    reportSize(CGSize(width: frame.width, height: frame.height))
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            } else {
                loaded = nil
            }
        }
        .task(id: comparing) {
            guard comparing, active, shot.editable, comparison == nil else { return }
            let source = roll.editSource(shot, recipe: shot.recipe)
            let frame = try? await EditPreview().render(
                url: source, recipe: shot.recipe, date: shot.date, compare: true)
            if !Task.isCancelled { comparison = frame }
        }
    }
}

private struct PageMovie: View {
    let url: URL
    let visible: Bool
    @Environment(\.scenePhase) private var phase
    @State private var resume = false
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player).task(id: url) {
            player?.pause()
            player = AVPlayer(url: url)
            if visible && phase == .active { player?.play() } else { resume = true }
        }.onChange(of: visible && phase == .active) { allowed in
            if allowed {
                if resume { player?.play(); resume = false }
            } else {
                resume = player?.timeControlStatus != .paused
                player?.pause()
            }
        }.onDisappear {
            player?.pause(); player = nil; resume = false
        }
    }
}

struct PhotoPager: View {
    let roll: PhotoRoll
    let shot: Shot
    let previous: Shot?
    let next: Shot?
    let onSelect: (Shot) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var imageSize: CGSize = .zero
    @State private var translation: CGSize = .zero
    @GestureState private var touching = false
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var before = false
    private var pinching: Bool { pinch != 1 }
    @State private var moved = false
    private let gap: CGFloat = 12
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.2) }
    private var residents: [Shot] { [previous, shot, next].compactMap { $0 } }
    private func page(_ id: UUID) -> CGFloat {
        if previous?.id == id { return -1 }
        if next?.id == id { return 1 }
        return 0
    }
    private func geometry(_ size: CGSize, scale value: CGFloat) -> PhotoPaging {
        PhotoPaging(viewport: size, image: imageSize, scale: value, start: offset)
    }
    private func motion(_ geometry: PhotoPaging, projected: CGSize) -> PhotoPaging.Motion {
        geometry.motion(
            translation: translation, projected: projected, previous: previous != nil, next: next != nil)
    }
    private func select(_ target: Shot?) {
        guard let target else { return }
        withAnimation(animation) {
            scale = 1; offset = .zero; translation = .zero
            imageSize = .zero
            onSelect(target)
        }
    }
    private func panGesture(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { event in
                guard !pinching, !before else { return }
                moved = true; translation = event.translation
            }
            .onEnded { event in
                guard moved, !pinching, !before else { translation = .zero; return }
                let result = geometry(size, scale: scale).motion(
                    translation: event.translation, projected: event.predictedEndTranslation,
                    previous: previous != nil, next: next != nil)
                moved = false
                if result.dismiss { translation = .zero; onClose(); return }
                if result.page != 0 { select(result.page > 0 ? next : previous); return }
                withAnimation(animation) {
                    offset = result.offset; translation = .zero
                }
            }
    }
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let geometry = geometry(size, scale: scale * pinch)
            let pose = motion(geometry, projected: translation)
            let shrink = 1 - min(0.24, pose.pull / max(1, size.height) * 0.58)
            ZStack {
                ForEach(residents) { item in
                    let current = item.id == shot.id
                    content(item, active: current, viewport: size)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(current ? geometry.scale : 1)
                        .offset(current ? pose.offset : .zero)
                        .frame(width: size.width, height: size.height).clipped()
                        .scaleEffect(current ? shrink : 1)
                        .offset(x: page(item.id) * (size.width + gap) + pose.slide, y: current ? pose.pull : 0)
                        .allowsHitTesting(current).accessibilityHidden(!current)
                }
            }.frame(width: size.width, height: size.height).clipped().contentShape(Rectangle())
                .simultaneousGesture(panGesture(size))
                .onChange(of: touching) { pressed in
                    if !pressed && moved { moved = false; withAnimation(animation) { translation = .zero } }
                }
                .onChange(of: size) { _ in reset() }
                .onChange(of: shot.revision) { _ in reset() }
                .onChange(of: pinch) { amount in if amount != 1 { moved = false; translation = .zero } }
                .accessibilityIdentifier("photo.pager")
                .accessibilityScrollAction { edge in
                    if edge == .trailing { select(next) }
                    if edge == .leading { select(previous) }
                }
        }
    }
    private func reset() {
        scale = 1; offset = .zero; translation = .zero; moved = false
    }
    @ViewBuilder private func content(_ item: Shot, active: Bool, viewport: CGSize) -> some View {
        if active && item.kind == .movie {
            PageMovie(url: roll.output(item), visible: !moved)
        } else if active && item.kind == .livePhoto {
            LivePlayer(photo: roll.output(item), movie: roll.companion(item), visible: !moved)
        } else {
            ResidentPhoto(
                shot: item, roll: roll, active: active, comparing: active && item.editable && before && !moved
            ) { size in
                if item.id == shot.id { imageSize = size }
            }
            .frame(width: viewport.width, height: viewport.height).contentShape(Rectangle())
            .compareWhileHeld($before)
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    guard active else { return }
                    let value: CGFloat = scale > 1 ? 1 : 2.5
                    let motion = geometry(viewport, scale: value)
                    withAnimation(animation) {
                        scale = value; offset = motion.zoomAt(tap.location)
                    }
                }
            )
            .simultaneousGesture(
                MagnificationGesture().updating($pinch) { value, state, _ in state = value }
                    .onEnded { value in
                        let motion = geometry(viewport, scale: scale * value)
                        moved = false
                        withAnimation(animation) {
                            scale = motion.scale
                            offset = motion.clamp(offset)
                            translation = .zero
                        }
                    })
        }
    }
}
