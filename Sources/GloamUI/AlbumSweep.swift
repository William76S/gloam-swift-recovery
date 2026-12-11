import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct AlbumTileRects: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct AlbumSweep<Contents: View>: View {
    let selecting: Bool
    let ids: [UUID]
    let columns: Int
    let newestFirst: Bool
    let filter: String
    @Binding var selected: Set<UUID>
    @ViewBuilder let contents: () -> Contents
    @State private var rects: [UUID: CGRect] = [:]
    @State private var sweep: AlbumSelection?
    @State private var edge = 0
    @State private var scrolling = false
    @State private var hasPositioned = false
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { reader in
                ScrollView {
                    contents()
                }
                .coordinateSpace(name: "AlbumGrid")
                .onPreferenceChange(AlbumTileRects.self) { if selecting { rects = $0 } }
                .scrollDisabled(sweep != nil)
                .simultaneousGesture(gesture(height: viewport.size.height), including: selecting ? .all : .subviews)
                .onChange(of: touching) { isDown in if !isDown { finish() } }
                .onChange(of: selecting) { enabled in
                    finish(); if !enabled { rects.removeAll() }
                }
                .onChange(of: filter) { _ in
                    finish(); position(reader)
                }
                .onChange(of: newestFirst) { _ in
                    finish(); position(reader)
                }
                .onChange(of: ids) { _ in
                    finish()
                    if !hasPositioned && !ids.isEmpty { position(reader) }
                }
                .task { if !hasPositioned && !ids.isEmpty { await Task.yield(); position(reader) } }
                .task(id: edge) {
                    let direction = edge
                    guard direction != 0 else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 195_000_000) } catch { return }
                        guard let next = sweep?.adjacent(direction, columns: columns), edge == direction else {
                            return
                        }
                        if let updated = sweep?.update(to: next) { selected = updated }
                        withAnimation(.linear(duration: 0.18)) {
                            reader.scrollTo(next, anchor: UnitPoint(x: 0.5, y: direction > 0 ? 0.78 : 0.18))
                        }
                    }
                }
            }
        }
    }
    private func position(_ proxy: ScrollViewProxy) {
        hasPositioned = !ids.isEmpty
        if newestFirst {
            proxy.scrollTo("albumStart", anchor: .top)
        } else {
            proxy.scrollTo("albumEnd", anchor: .bottom)
        }
    }
    private func finish() { sweep = nil; edge = 0; scrolling = false }
    private func hit(_ point: CGPoint) -> UUID? {
        rects.first { $0.value.contains(point) }?.key
    }
    private func gesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .named("AlbumGrid"))
            .updating($touching) { _, state, _ in state = true }
            .onChanged { event in
                guard selecting, !scrolling else { return }
                if sweep == nil {
                    guard abs(event.translation.width) > abs(event.translation.height),
                        let start = hit(event.startLocation)
                    else {
                        scrolling = true
                        return
                    }
                    sweep = AlbumSelection(start: start, ids: ids, selected: selected)
                }
                let p = event.location
                if let end = hit(p), let updated = sweep?.update(to: end) { selected = updated }
                edge = p.y < 67 ? -1 : p.y > height - 80 ? 1 : 0
            }
            .onEnded { _ in finish() }
    }
}
