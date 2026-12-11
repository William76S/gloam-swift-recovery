import SwiftUI
import PhotosUI
import AVKit
#if SWIFT_PACKAGE
    import GloamKit
#endif

private struct Day: Identifiable {
    let id: Date
    let items: [Shot]
}
struct LibraryView: View {
    @ObservedObject var model: CameraStore
    @State private var filter = "all"
    @State private var showFilters = false
    @State private var multiple = false
    @State private var selected = Set<UUID>()
    @State private var importing = false
    @State private var picking = false
    @State private var imports: [PhotosPickerItem] = []
    @State private var message: String?
    @State private var showDelete = false
    private var visible: [Shot] {
        model.visibleShots.filter { shot in
            switch filter {
            case "all": return true
            case "favorites": return model.favorites.contains(shot.id)
            default: return shot.recipe.camera.id == filter
            }
        }
    }
    private var days: [Day] {
        let grouped = Dictionary(grouping: visible, by: { Calendar.current.startOfDay(for: $0.date) })
        return grouped.keys.sorted { model.options.newestFirst ? $0 > $1 : $0 < $1 }.map {
            Day(id: $0, items: grouped[$0] ?? [])
        }
    }
    private var chosen: [Shot] { visible.filter { selected.contains($0.id) } }
    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Color.black.ignoresSafeArea()
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(days) { day in
                            Section {
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3),
                                    spacing: 2
                                ) {
                                    ForEach(day.items) { shot in thumbnail(shot) }
                                }
                            } header: {
                                HStack {
                                    Text(day.id.formatted(date: .long, time: .omitted)).font(
                                        .system(size: 20, weight: .semibold)
                                    )
                                    .minimumScaleFactor(0.65).lineLimit(1)
                                    Spacer()
                                }.frame(height: 48).padding(.leading, 20).padding(.trailing, 120).background(.black)
                            }
                        }
                        Color.clear.frame(height: 195)
                    }
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button {
                        showFilters = true
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease").circleButton()
                    }
                    .accessibilityLabel("Filter").contextMenu { Button("Import") { picking = true } }
                    Button {
                        multiple.toggle(); selected.removeAll()
                    } label: {
                        Image(systemName: multiple ? "xmark" : "checkmark.square").foregroundStyle(
                            multiple ? Brand.orange : .white
                        ).circleButton()
                    }.accessibilityLabel("Select")
                }.font(.system(size: 19, weight: .semibold)).padding(.trailing, 12).padding(.top, 2)
                VStack(spacing: 50) {
                    Spacer()
                    Button {
                        model.selection = nil
                    } label: {
                        Image(systemName: "camera.fill").foregroundStyle(.black).font(.system(size: 22)).frame(
                            width: 56, height: 56
                        ).background(.white, in: Circle())
                    }.accessibilityLabel("Camera").contextMenu { Button("Import") { picking = true } }
                    if multiple { selectionBar }
                }.padding(.bottom, multiple ? 2 : 68)
                if showFilters {
                    Color.black.opacity(0.42).ignoresSafeArea().onTapGesture { showFilters = false }
                    filterMenu.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 68).padding(
                        .top, 48)
                }
                if importing {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.5))
                }
            }
            .buttonStyle(.plain).foregroundStyle(Color.white)
            .navigationDestination(for: UUID.self) { id in
                if let shot = model.shots.first(where: { $0.id == id }) { DetailView(model: model, shot: shot) }
            }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
            .photosPicker(isPresented: $picking, selection: $imports, maxSelectionCount: 12, matching: .images)
            .onChange(of: imports) { items in if !items.isEmpty { importImages(items) } }
            .confirmationDialog("删除选中的 \(selected.count) 项？", isPresented: $showDelete, titleVisibility: .visible) {
                Button("删除本地文件", role: .destructive) { removeSelected() }
                Button("取消", role: .cancel) {}
            }
            .alert("Gloam", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    @ViewBuilder private func thumbnail(_ shot: Shot) -> some View {
        let tile = Color.graphite.aspectRatio(1, contentMode: .fit)
            .overlay(DiskImage(url: model.roll.preview(shot)))
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if model.favorites.contains(shot.id) { Image(systemName: "heart.fill") }
                    if shot.kind == .movie { Image(systemName: "video.fill") }
                    if shot.hasRaw { Text("RAW").font(.caption2.bold()) }
                }.shadow(radius: 3).padding(7)
            }
            .overlay {
                if selected.contains(shot.id) {
                    ZStack(alignment: .bottomTrailing) {
                        Color.black.opacity(0.35);
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.orange).padding(6)
                    }
                }
            }.clipped().contentShape(Rectangle())
        if multiple {
            Button {
                if !selected.insert(shot.id).inserted { selected.remove(shot.id) }
            } label: {
                tile
            }
        } else {
            NavigationLink(value: shot.id) { tile }
                .contextMenu {
                    Button(
                        label(model.favorites.contains(shot.id) ? "album.unfavorite" : "album.favorite", "Favorite")
                    ) { model.favorite(shot) }
                    ShareLink(item: model.roll.output(shot)) { Text(label("album.action.share", "Share")) }
                }
        }
    }
    private var selectionBar: some View {
        HStack(spacing: 8) {
            Button {
                selected = selected.count == visible.count ? [] : Set(visible.map(\.id))
            } label: {
                Text(
                    Locale.preferredLanguages.first?.hasPrefix("zh") == true
                        ? "已选 \(chosen.count) 项" : "\(chosen.count) selected"
                )
                .font(.system(size: 15, weight: .semibold)).padding(.horizontal, 9).frame(height: 38).background(
                    Brand.orange, in: Capsule())
            }
            Button {
                showDelete = true
            } label: {
                Image(systemName: "trash").frame(width: 42, height: 42)
            }.disabled(chosen.isEmpty)
            ShareLink(items: chosen.map(model.roll.output)) {
                Image(systemName: "square.and.arrow.up").frame(width: 42, height: 42)
            }.disabled(chosen.isEmpty)
            Menu {
                Button(label("album.action.select-all", "Select All")) { selected = Set(visible.map(\.id)) }
                Button(label("album.action.deselect-all", "Deselect All")) { selected.removeAll() }
                Button(label("album.favorite", "Favorite")) { model.favorites.formUnion(selected) }
                Button(label("album.unfavorite", "Unfavorite")) { model.favorites.subtract(selected) }
                Button(label("settings.export-to-photos", "Export")) {
                    let list = chosen; Task { for shot in list { await model.export(shot) } }
                }
                Button("Import") { picking = true }
            } label: {
                Image(systemName: "ellipsis").frame(width: 42, height: 42)
            }
        }.frame(height: 56).padding(.horizontal, 10).background(Color(white: 0.135), in: Capsule())
            .font(.system(size: 19)).overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }

    private var filterMenu: some View {
        let used = CameraStyle.menuOrder.filter { camera in
            model.shots.contains(where: { $0.recipe.camera.id == camera.id })
        }
        return VStack(spacing: 0) {
            Capsule().fill(.gray.opacity(0.45)).frame(width: 36, height: 4).padding(.vertical, 8)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    row(
                        "all", label("album.filter.all-photos", "All Photos"), model.shots.count, "photo.stack.fill"
                    )
                    row(
                        "favorites", label("album.filter.favorites", "Favorites"),
                        model.shots.filter { model.favorites.contains($0.id) }.count, "heart.fill")
                    ForEach(used) { cam in
                        row(
                            cam.id, cam.name, model.shots.filter { $0.recipe.camera.id == cam.id }.count,
                            cam.artwork)
                    }
                    if used.isEmpty {
                        Button("Import") {
                            showFilters = false; picking = true
                        }.frame(height: 50).foregroundStyle(Brand.orange)
                    }
                }
            }.frame(height: CGFloat(min(7, 2 + max(1, used.count))) * 50)
        }.frame(width: 258).background(Color(white: 0.16).opacity(0.97), in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.11), lineWidth: 0.5)).shadow(
                radius: 20)
    }
    private func row(_ id: String, _ title: String, _ count: Int, _ art: String) -> some View {
        Button {
            filter = id; selected.removeAll(); showFilters = false
        } label: {
            HStack(spacing: 12) {
                if id == "all" || id == "favorites" {
                    Image(systemName: art).font(.system(size: 21)).foregroundStyle(
                        id == "favorites" ? .red : .white
                    ).frame(width: 26)
                } else {
                    Artwork(name: art).frame(width: 27, height: 27)
                }
                Text(title).lineLimit(1).minimumScaleFactor(0.7); Spacer()
                HStack(spacing: 6) {
                    Text("\(count)").foregroundStyle(.secondary)
                    Image(systemName: filter == id ? "checkmark.circle.fill" : "circle").foregroundStyle(
                        filter == id ? Brand.orange : .gray.opacity(0.38)
                    ).font(.system(size: 18))
                }
            }.font(.system(size: 16, weight: .medium)).padding(.horizontal, 16).frame(height: 50).contentShape(
                Rectangle())
        }
    }
    private func removeSelected() {
        let items = chosen
        Task {
            do { for shot in items { try await model.roll.remove(shot); model.favorites.remove(shot.id) } } catch {
                message = error.localizedDescription
            }
            model.reload(); selected.removeAll(); multiple = false; filter = "all"
        }
    }
    private func importImages(_ items: [PhotosPickerItem]) {
        importing = true
        let style = model.recipe
        Task {
            defer { imports = []; importing = false }
            for item in items {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        throw CameraProblem.cannotDecode
                    }
                    let result = try await model.roll.save(photo: data, recipe: style, keepOriginal: true)
                    await model.finish(result)
                } catch { message = error.localizedDescription }
            }
            filter = "all"
        }
    }
}

struct DetailView: View {
    @ObservedObject var model: CameraStore
    let shot: Shot
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var player: AVPlayer?
    @State private var before = false
    @State private var scale: CGFloat = 1
    @State private var editing = false
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left").circleButton()
                    }
                    Spacer()
                    Menu {
                        Button(label("settings.export-to-photos", "Export")) { Task { await model.export(shot) } }
                        if shot.hasRaw { ShareLink(item: model.roll.raw(shot)) { Text("DNG") } }
                        if shot.kind == .photo {
                            Button(label("album.action.copy-parameters", "Copy")) { model.recipe = shot.recipe }
                        }
                    } label: {
                        Image(systemName: "ellipsis").circleButton()
                    }
                }
                VStack(spacing: 4) {
                    Text(shot.recipe.camera.name).font(.system(size: 15, weight: .bold))
                    Text(shot.recipe.film.name).font(.system(size: 12))
                }.frame(width: 160, height: 44).background(Color(white: 0.135), in: Capsule())
            }.font(.system(size: 20, weight: .semibold)).padding(.horizontal, 16).padding(.top, 16)
            Group {
                if shot.kind == .movie {
                    VideoPlayer(player: player).onAppear {
                        player = AVPlayer(url: model.roll.output(shot)); player?.play()
                    }
                    .onDisappear {
                        player?.pause(); player = nil
                    }
                } else {
                    DiskImage(
                        url: before && shot.hasOriginal ? model.roll.original(shot) : model.roll.output(shot),
                        maxSize: 2500, fill: false
                    )
                    .scaleEffect(scale).clipped().contentShape(Rectangle())
                    .onTapGesture(count: 2) { withAnimation { scale = scale > 1 ? 1 : 2 } }
                    .gesture(
                        MagnificationGesture().onChanged { scale = min(5, max(1, $0)) }.onEnded { _ in
                            withAnimation { scale = 1 }
                        }
                    )
                    .onLongPressGesture(minimumDuration: 0.28, perform: {}, onPressingChanged: { before = $0 })
                }
            }.padding(.horizontal, 8).frame(maxHeight: .infinity)
            ZStack {
                HStack {
                    ShareLink(item: model.roll.output(shot)) {
                        Image(systemName: "square.and.arrow.up").circleButton()
                    }
                    Spacer()
                    Button {
                        deleting = true
                    } label: {
                        Image(systemName: "trash").circleButton()
                    }
                }
                HStack(spacing: 0) {
                    Button {
                        model.favorite(shot)
                    } label: {
                        Image(systemName: "heart.fill").foregroundStyle(
                            model.favorites.contains(shot.id) ? Brand.orange : .white
                        ).frame(width: 48, height: 44)
                    }
                    Button {
                        editing = true
                    } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 48, height: 44)
                    }.disabled(shot.kind == .movie)
                }.background(Color(white: 0.135), in: Capsule())
            }.font(.system(size: 21)).padding(.horizontal, 16).padding(.bottom, 16)
        }.background(.black).preferredColorScheme(.dark).foregroundStyle(.white).buttonStyle(.plain)
            .overlay {
                if let toast = model.toast { Text(toast).padding(9).background(.ultraThinMaterial, in: Capsule()) }
            }
            #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(isPresented: $editing) { PhotoEditor(model: model, shot: shot) }
            .confirmationDialog("从本地相册删除？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除本地文件", role: .destructive) {
                    Task {
                        do {
                            try await model.roll.remove(shot); model.favorites.remove(shot.id); dismiss();
                            model.shots.removeAll { $0.id == shot.id }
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
                                    recipe.selectFilm(film); recipe.strength = 1; history.apply(recipe)
                                }
                            }
                        }
                    }
                } label: {
                    Text(recipe.camera.name + " · " + recipe.film.name)
                }
                Button(label("editor.reset", "Reset")) {
                    recipe = Recipe(film: recipe.film); history.apply(recipe)
                }
            }.padding(.horizontal)
            Form { Adjustments(recipe: $recipe) { history.apply(recipe) } }.formStyle(.grouped)
        }.disabled(busy).navigationTitle(label("editor.category.adjust", "Adjust"))
            #if os(iOS)
                .toolbar(.visible, for: .navigationBar)
            #endif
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
