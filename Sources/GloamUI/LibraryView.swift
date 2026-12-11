import SwiftUI
import PhotosUI
import AVKit
#if SWIFT_PACKAGE
    import GloamKit
#endif

struct LibraryView: View {
    @ObservedObject var model: CameraStore
    @Environment(\.dismiss) var dismiss
    @State private var selection: [PhotosPickerItem] = []
    @State private var importing = false
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 220), spacing: 3)], spacing: 3) {
                    ForEach(model.visibleShots) { shot in
                        NavigationLink {
                            DetailView(model: model, shot: shot)
                        } label: {
                            Color.graphite.aspectRatio(1, contentMode: .fit)
                                .overlay(DiskImage(url: model.roll.preview(shot)))
                                .overlay(alignment: .bottomLeading) {
                                    HStack(spacing: 3) {
                                        if shot.kind == .movie { Image(systemName: "video.fill") }
                                        if shot.hasRaw { Text("RAW") }
                                        Text(shot.recipe.film.name)
                                    }.font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                                        .padding(4).background(
                                            .black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4)
                                        ).padding(4)
                                }
                        }.buttonStyle(.plain)
                    }
                }.padding(6)
            }
            .overlay {
                if importing {
                    ProgressView("导入并冲洗").padding(18).background(
                        .regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                } else if model.shots.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "photo.on.rectangle.angled").font(.largeTitle)
                        Text("拍摄或导入一张照片开始调色").foregroundStyle(.secondary)
                    }
                }
            }.navigationTitle("相册")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    PhotosPicker(selection: $selection, maxSelectionCount: 12, matching: .images) {
                        Label("导入", systemImage: "plus")
                    }.disabled(importing)
                }
            }
            .interactiveDismissDisabled(importing)
            .onChange(of: selection) { items in
                guard !items.isEmpty else { return }
                importing = true
                let style = model.recipe
                Task {
                    defer { selection = []; importing = false }
                    for picked in items {
                        do {
                            guard let data = try await picked.loadTransferable(type: Data.self) else {
                                throw CameraProblem.cannotDecode
                            }
                            let saved = try await model.roll.save(photo: data, recipe: style, keepOriginal: true)
                            await model.finish(saved)
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
            .alert("导入失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") {}
            } message: {
                Text(failure ?? "")
            }
        }
    }
}

struct DetailView: View {
    @ObservedObject var model: CameraStore
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    @State private var delete = false
    @State private var player: AVPlayer?
    @State private var holding = false
    var body: some View {
        VStack {
            Text(shot.date, style: .date).font(.caption).foregroundStyle(.secondary)
            if shot.kind == .movie {
                VideoPlayer(player: player)
                    .onAppear {
                        player = AVPlayer(url: model.roll.output(shot)); player?.play()
                    }
                    .onDisappear {
                        player?.pause(); player = nil
                    }
            } else {
                DiskImage(
                    url: holding && shot.hasOriginal ? model.roll.original(shot) : model.roll.output(shot),
                    maxSize: 2200, fill: false
                )
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { _ in holding = true }.onEnded { _ in holding = false
                    })
                if shot.hasOriginal { Text(holding ? "底片" : "按住照片查看底片").font(.caption).foregroundStyle(.secondary) }
            }
            if let message = model.toast { Text(message).font(.footnote) }
            HStack(spacing: 24) {
                ShareLink(item: model.roll.output(shot)) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("分享")
                if shot.hasRaw {
                    ShareLink(item: model.roll.raw(shot)) { Text("DNG").font(.caption.bold()) }
                }
                Button {
                    Task { await model.export(shot) }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }.accessibilityLabel("导出")
                if shot.kind == .photo {
                    NavigationLink {
                        PhotoEditor(model: model, shot: shot)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }.accessibilityLabel("编辑")
                }
                Button(role: .destructive) {
                    delete = true
                } label: {
                    Image(systemName: "trash")
                }.accessibilityLabel("删除")
            }.font(.title3).padding()
        }.navigationTitle(shot.title)
            .confirmationDialog("从本地相册删除？", isPresented: $delete, titleVisibility: .visible) {
                Button("删除本地文件", role: .destructive) {
                    Task {
                        do {
                            try await model.roll.remove(shot); model.shots.removeAll { $0.id == shot.id }; dismiss()
                        } catch { model.show(error.localizedDescription) }
                    }
                }
                Button("取消", role: .cancel) {}
            }
    }
}

struct PhotoEditor: View {
    @ObservedObject var model: CameraStore
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    @State private var recipe: Recipe
    @State private var history: EditHistory
    @State private var rendered: CGImage?
    @State private var busy = false
    @State private var errorText: String?
    init(model: CameraStore, shot: Shot) {
        self.model = model; self.shot = shot
        var r = shot.recipe
        if !shot.hasOriginal {
            r = Recipe(film: r.film); r.strength = 0; r.grain = 0; r.vignette = 0
        }
        _recipe = State(initialValue: r)
        _history = State(initialValue: EditHistory(r))
    }
    var body: some View {
        VStack {
            if let rendered {
                Image(decorative: rendered, scale: 1).resizable().scaledToFit().frame(
                    maxWidth: .infinity, maxHeight: 310)
            } else if errorText == nil {
                ProgressView().frame(height: 145)
            }
            if let errorText { Text(errorText).font(.footnote) }
            HStack(spacing: 16) {
                Button {
                    history.undo(); recipe = history.current
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }.disabled(!history.canUndo)
                Button {
                    history.redo(); recipe = history.current
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }.disabled(!history.canRedo)
                Spacer()
                Menu {
                    ForEach(Catalog.cameras) { cam in
                        Menu(cam.name) {
                            ForEach(cam.films) { film in
                                Button(film.name) {
                                    recipe.filmID = film.id; recipe.strength = 1; history.apply(recipe)
                                }
                            }
                        }
                    }
                } label: {
                    Text(recipe.camera.name + " · " + recipe.film.name)
                }
                Button("重置") {
                    recipe = Recipe(film: recipe.film); history.apply(recipe)
                }
            }.padding(.horizontal)
            Form { Adjustments(recipe: $recipe) { history.apply(recipe) } }.formStyle(.grouped)
        }.disabled(busy).navigationTitle("调色")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "保存中" : "另存") { save() }.disabled(busy)
                }
            }
            .task(id: recipe) {
                let style = recipe, date = shot.date, url = model.roll.original(shot)
                do {
                    try await Task.sleep(nanoseconds: 75_000_000)
                    let frame = try await Task.detached(priority: .userInitiated) {
                        let engine = FilmRenderer.shared
                        let img = try engine.decode(Data(contentsOf: url, options: .mappedIfSafe), maxSide: 1024)
                        return try engine.cgImage(engine.process(img, recipe: style, date: date))
                    }.value
                    try Task.checkCancellation()
                    rendered = frame; errorText = nil
                } catch is CancellationError {} catch {
                    if !Task.isCancelled { errorText = error.localizedDescription }
                }
            }
    }
    private func save() {
        busy = true
        let url = model.roll.original(shot), style = recipe
        Task {
            defer { busy = false }
            do {
                let raw = try await Task.detached { try Data(contentsOf: url, options: .mappedIfSafe) }.value
                let item = try await model.roll.save(photo: raw, recipe: style, date: shot.date, keepOriginal: true)
                await model.finish(item); dismiss()
            } catch { errorText = error.localizedDescription }
        }
    }
}
