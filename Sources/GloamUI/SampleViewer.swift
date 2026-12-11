import SwiftUI
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct SampleViewer: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) private var dismiss
    @State private var choice: Film?
    @State private var photo: CGImage?
    @State private var failed = false
    @State private var page = 0
    @State private var retry = 0
    @State private var previewer = EditPreview()

    private var selected: Film { choice ?? model.recipe.film }
    private var camera: CameraStyle { model.recipe.camera }
    private var profiles: [Film] { camera.menuFilms.isEmpty ? camera.films : camera.menuFilms }
    private struct Sample: Identifiable {
        let url: URL
        let date: Date
        let prepared: Bool
        var id: URL { url }
    }
    private var samples: [Sample] {
        var images = (SampleGroup.index[selected.id]?.local ?? []).map {
            Sample(url: $0, date: Date(timeIntervalSince1970: 0), prepared: true)
        }
        if images.isEmpty, let fallback = Resources.image("04_T3_5205E_06") {
            images.append(Sample(url: fallback, date: Date(), prepared: false))
        }
        let local = model.shots.lazy.filter { $0.kind == .photo && $0.hasOriginal }.prefix(6)
        images += local.map { Sample(url: model.roll.original($0), date: $0.date, prepared: false) }
        return images
    }
    var body: some View {
        let items = samples
        let current = items.indices.contains(page) ? items[page] : items.first
        let film = selected
        VStack(spacing: 0) {
            ZStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left").font(.title2).circleButton()
                    }
                    Spacer()
                    if items.count > 1 {
                        Text("\(min(page+1,items.count)) / \(items.count)").font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 14)
                Text(camera.name).font(.headline)
            }.padding(.vertical, 6)
            if profiles.count > 1 { picker }
            ZStack {
                if let photo {
                    Image(decorative: photo, scale: 1).resizable().scaledToFit()
                } else if failed {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.title2)
                        Text(label("sample-gallery.load-failed", "Failed to Load")).foregroundStyle(.secondary)
                        Button(localized("重试", "Retry")) { retry += 1 }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 22).onEnded { gesture in
                        let x = gesture.translation.width
                        guard abs(x) > 40, abs(x) > abs(gesture.translation.height) else { return }
                        page = min(max(0, items.count - 1), max(0, page + (x < 0 ? 1 : -1)))
                    }
                )
                .accessibilityAdjustableAction { move in
                    page = min(max(0, items.count - 1), max(0, page + (move == .increment ? 1 : -1)))
                }
            footer(film, current)
        }.background(.black).buttonStyle(.plain).foregroundStyle(.white)
            .task(id: film.id + "#\(page)-\(retry)") {
                failed = false; photo = nil
                guard let current else { failed = true; return }
                var style = model.recipe
                style.selectFilm(film)
                if current.prepared {
                    style = Recipe(film: film)
                    style.grain = 0; style.strength = 0; style.vignette = 0
                }
                do {
                    let image = try await previewer.render(url: current.url, recipe: style, date: current.date)
                    try Task.checkCancellation()
                    photo = image
                } catch { if !Task.isCancelled { failed = true } }
            }
    }
    private var picker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(profiles) { film in
                        Button {
                            choice = film; page = 0
                        } label: {
                            HStack(spacing: 6) {
                                Artwork(name: film.artwork).frame(width: 32, height: 24).clipShape(
                                    RoundedRectangle(cornerRadius: 4))
                                Text(film.name).font(.system(size: 13, weight: .medium))
                            }.padding(.horizontal, 10).frame(height: 40)
                                .background(film == selected ? Brand.orange : Brand.button, in: Capsule())
                        }.id(film.id).accessibilityAddTraits(film == selected ? .isSelected : [])
                    }
                }.padding(.horizontal, 16)
            }.frame(height: 56).onAppear { proxy.scrollTo(selected.id) }
                .onChange(of: selected.id) { id in withAnimation { proxy.scrollTo(id) } }
        }
    }
    private func footer(_ film: Film, _ sample: Sample?) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Artwork(name: film.artwork).frame(width: 48, height: 36).clipShape(
                    RoundedRectangle(cornerRadius: 7))
                Text(film.name).font(.headline)
                Spacer()
                Button {
                    model.choose(film); dismiss(); model.selection = nil
                } label: {
                    Text(label("film-menu.try-now", "Try Now")).font(.system(size: 16, weight: .bold))
                        .padding(.horizontal, 15).frame(height: 36).background(Brand.orange, in: Capsule())
                }
            }
            if !film.sampleDescription.isEmpty {
                Text(film.sampleDescription).font(.system(size: 13)).lineLimit(4).foregroundStyle(.secondary)
            }
            HStack(spacing: 7) {
                if page == 0 { Artwork(name: "02_App").frame(width: 20, height: 20).clipShape(Circle()) }
                Text(
                    sample?.prepared == true
                        ? localized("Gloam 原版样片", "Gloam sample")
                        : localized("本机预览 · 以当前设置生成", "Local preview · Current settings"))
            }.font(.caption2).foregroundStyle(.secondary)
        }.padding(16).background(Brand.panel)
    }
}
